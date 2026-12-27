import AppKit
import HushCore

// One read's wait for a woken tab's load, which the page's change or its time running out ends once.
@MainActor
final class LoadWait {
    let page: HushPage
    let past: Int
    let done: (Bool) -> Void

    init(page: HushPage, past: Int, done: @escaping (Bool) -> Void) {
        self.page = page
        self.past = past
        self.done = done
    }
}

// The shell: the window, the sidebar and the menus. It reaches the engine only through the Hush* types.
@MainActor
final class AppController: NSObject, NSApplicationDelegate {
    struct Options {
        var testDir: URL?
        var startURL = URL(string: "https://www.google.com")!
        var engineArgs: [String] = []
        var unclaimedAfter: TimeInterval = 10 * 60
        var dialogTimeout: TimeInterval = 120
        var awakeFor: TimeInterval = 30
        var workingFor: TimeInterval = 30
        // 95% of the pauses between two agent steps are shorter than this.
        var napAfter: TimeInterval = 2 * 60
        // Nil leaves each tab to SleepPolicy, and a number is the limit for every kind at normal pressure.
        var sleepAfter: TimeInterval?
        var archiveAfter: TimeInterval?
        // Where a test instance gets a packed extension in place of the Chrome Web Store. Without it a test instance downloads none.
        var store: URL?
        // The claude a test instance runs for Ask Claude. Without it a test instance has no Ask row.
        var claude: URL?
        // Tests shorten an hour so a script's repeat comes round in seconds.
        var hour: TimeInterval = 3600
        // A test instance keeps its profile in Engine and treats Guard in its folder as the guarded folder.
        var guardStandIn = false
        // The engine's own watchdog ends a slow teardown at 10 s, so this one waits a little longer.
        var quitWatch: TimeInterval = 12
        // The engine's main loop returns within about 10 ms of a quit that nothing holds, so 2 s is a held one.
        // The user's Hush can take 50 ms to close a browser at a quit and a test instance takes 3 ms, so a test stretches that wait.
        var closeGap: TimeInterval = 0
        // A fast copy can end before a test's quit lands, so a test holds each Arc history batch after the first with its visits added and not yet stored.
        var arcHistoryHold: TimeInterval = 0
        // A debugging client that attaches to every page waits forever on one with no renderer, so the harness keeps restored tabs awake.
        var restoredAwake = false
        // The bench times Hush as the user runs it, so its instances skip the waits a test's reply adds.
        var bench = false
        // hush-update reopens Hush the way it was, so a Hush that was behind or hidden opens without taking the front.
        var afterUpdate: UpdatePolicy.Relaunch?
    }

    let options: Options
    private(set) var main: BrowserWindow!
    var windows: [BrowserWindow] = []
    var storeAdding: StoreAdding?
    var storeFailure: StoreNote?
    var privateCount = 0
    // The window a debug state read describes while it runs, so one set of readers serves every window.
    var stateWindow: BrowserWindow?
    var subject: BrowserWindow { stateWindow ?? main }
    weak var lastKeyed: BrowserWindow?
    weak var lastPrivate: BrowserWindow?
    // A sheet on a window, such as a file chooser, takes key while it shows, so the sheet's parent counts too.
    var browser: BrowserWindow? {
        let key = NSApp.keyWindow
        let front = key?.sheetParent ?? key
        return windows.first { $0.window === front }
    }
    var lastBrowser: BrowserWindow { lastKeyed ?? main }
    var acting: BrowserWindow { browser ?? lastBrowser }
    var everySpaceTabs: [SpaceTabs] { windows.flatMap { $0.spaceTabs.values } }
    private(set) var engine: HushEngine!
    private(set) var spaces: Spaces!
    var devMode: DevMode?
    var screenSizes: ScreenSizeStore?
    private(set) var agents: AgentHost!
    private(set) var sites: SiteLog!
    private(set) var runs: ClaudeRuns!
    private(set) var updater: Updater!
    private(set) var whatsNew: WhatsNewStore!
    private(set) lazy var notifier = Notifier(testing: testing)
    private lazy var siteNotes = SiteNotes(notifier: notifier)
    // A site may bring its page forward only right after the user picked its banner, so no page takes the front by itself.
    var sitePick: (profile: HushProfile?, at: TimeInterval)?
    private(set) lazy var opener = FileOpener(testing: testing)
    var downloads = DownloadList()
    // A private download row shows only in the private windows and goes with the last of them.
    var privateDownloads = DownloadList()
    private(set) var popups: [PopupWindow] = []
    var littles: [LittleWindow] = []
    var littleCount = 0
    private(set) var control: ControlServer?
    func tabID(of page: HushPage) -> String? { everySpaceTabs.lazy.compactMap { $0.id(of: page) }.first }
    // Each Space's pages when the quit began, since they close before the engine names the window that held them.
    private var quitPages: [String: [SessionPage]] = [:]
    private(set) var quitting = false
    // Each saved Little window's place in tabs.json by its browser, so the engine's id for its closed window lands on its entry.
    private var quitLittles: [String: Int] = [:]
    // A save rewrites tabs.json whole, so it keeps the Little windows a launch hasn't brought back yet and the ones an import brought for the next launch.
    var pendingLittles: [SavedLittle] = []
    lazy var favoriteIcons = FavoriteIcons(folder: supportDir.appending(path: "favorite-icons"))
    lazy var session = SessionStore(url: supportDir.appending(path: "tabs.json")) { [unowned self] in collectTabs() }
    var tabsFile: TabsFile {
        get { session.file }
        _modify { yield &session.file }
    }
    func sharedList(of space: String) -> TabList? { (main.spaceTabs[space]?.list ?? tabsFile.spaces[space])?.shared }

    // The other windows take the list the moment an explicit edit lands.
    func shareShelf(_ space: String, list shared: TabList, from window: BrowserWindow) {
        for other in windows where other !== window {
            if other.spaceTabs[space] != nil { other.takeShared(shared, in: space) } else { other.refreshSidebarSoon() }
        }
        if window !== main, main.spaceTabs[space] == nil {
            var saved = tabsFile.spaces[space] ?? TabList()
            _ = saved.takeShelf(from: shared)
            tabsFile.spaces[space] = saved
            scheduleSave()
        }
        Log.line("shared list of \(space) changed in a \(window.isPrivate ? "private" : "main") window")
    }

    func setFavoriteOrder(_ order: [String], from window: BrowserWindow) {
        tabsFile.favorites = order
        scheduleSave()
        for other in windows where other !== window { other.refreshSidebarSoon() }
    }
    var archiveTimer: DispatchWorkItem?
    var repeatTimer: DispatchWorkItem?
    // The flag wins for one launch so tests keep short times, and only a menu pick changes the saved choice.
    var archiveAfter: TimeInterval = 12 * 60 * 60
    var quitArmed: TimeInterval = 0
    lazy var arcImport = ArcImporter(host: self, testDir: options.testDir, historyHold: options.arcHistoryHold)
    // The overlays built so far, so a scenario can check that a launch or a state read built none.
    var builtOverlays: [String] {
        let made: [(String, Bool)] = [
            ("panel", main.cardLater?.made != nil), ("find", main.findLater?.made != nil), ("peek", main.peekLater?.made != nil),
            ("recording", main.recordingLater?.made != nil), ("empty", main.emptyLater?.made != nil), ("permission", main.permissionPrompt?.built == true),
            ("devBar", main.shell?.devBar.made != nil), ("crash", main.stage?.cover.made != nil), ("hung", main.stage?.hangPrompt.made != nil),
            ("pick", main.stage?.pick.made != nil), ("boost", main.stage?.drawer.made != nil), ("pip", pipMade != nil),
        ]
        return made.filter(\.1).map(\.0)
    }
    private(set) var zaps: Zaps!
    private(set) var boosts: Boosts!
    private(set) var sharedExtensions: SharedExtensions!
    private(set) var extensionUpdates: ExtensionUpdates!
    // Nothing checks a store file's signature, so only a test instance may take it from another server.
    private(set) lazy var storeFetch = StoreFetch(endpoint: testing ? options.store.map(StoreEndpoint.init(base:)) : StoreEndpoint(),
                                                  folder: supportDir.appending(path: "store-downloads"))
    var storeHome: URL { (storeFetch.endpoint ?? StoreEndpoint()).home }
    // Claude's ask about the user's Spaces waits here, so the chat that asked and the page's prompt can each show it in turn.
    var waitingAsk: (ask: ClaudeAsk, answer: (Bool?) -> Void)?
    private(set) lazy var pageMenus = PageMenus(testing: testing)
    private(set) lazy var extensionsMenu = ExtensionsMenu { [unowned self] in acting }
    // Only a page's first floating video builds the panel, so a read asks pipMade.
    private(set) var pipMade: PiPWindow?
    var pipWindow: PiPWindow {
        if let pipMade { return pipMade }
        let made = PiPWindow(testing: testing)
        made.onBack = { [weak self] in self?.pipBack($0) }
        pipMade = made
        return made
    }
    // Links from other apps wait here until the first Space shows.
    var ready = false
    private var pendingURLs: [URL] = []
    lazy var tabSleep = TabSleep(override: options.sleepAfter, sleepsRestored: !options.restoredAwake, watchesSystem: !testing) { [weak self] page in
        self?.everySpaceTabs.lazy.compactMap { tabs in tabs.id(of: page).map { tabs.list.isPinned($0) } }.first == true ? .kept : .open
    }

    init(options: Options) {
        self.options = options
        super.init()
        main = BrowserWindow(app: self, kind: .main)
        windows = [main]
    }

    var testing: Bool { options.testDir != nil }

    // Test runs keep everything in their own folder, so they can run beside the user's Hush.
    var supportDir: URL {
        options.testDir ?? FileManager.default.homeDirectoryForCurrentUser.appending(path: "Library/Application Support/\(HushEngine.home)")
    }

    private(set) lazy var usage = Usage(url: supportDir.appending(path: "usage.json"))

    private(set) var profile = ProfileHome.Home(dir: URL(fileURLWithPath: "/"), guarded: false, moved: false)

    // The engine's profile holds cookies and saved passwords, so it lives in the folder macOS keeps other apps out of.
    private func settleProfile() throws -> ProfileHome.Home {
        let old = supportDir.appending(path: "Engine")
        guard testing else {
            return try ProfileHome.settle(old: old, guarded: ProfileBox.own?.appending(path: "Engine"))
        }
        guard options.guardStandIn else { return .init(dir: supportDir, guarded: false, moved: false) }
        let stand = supportDir.appending(path: "Guard")
        let there = FileManager.default.fileExists(atPath: stand.path)
        return try ProfileHome.settle(old: old, guarded: there ? stand.appending(path: "Engine") : nil)
    }

    // A test instance runs only the claude it was handed and reads its own settings, so it never touches the user's.
    private var claudePaths: ClaudeRuns.Paths {
        let home = FileManager.default.homeDirectoryForCurrentUser
        let agent = URL(fileURLWithPath: Bundle.main.object(forInfoDictionaryKey: "HushAgentDir") as? String ?? "agent")
        return ClaudeRuns.Paths(
            pinnedClaude: options.claude ?? (testing ? supportDir.appending(path: "no-claude") : nil), home: home,
            bun: home.appending(path: ".bun/bin/bun"),
            agent: agent.appending(path: "src/main.ts"),
            settings: options.testDir?.appending(path: "claude-settings.json") ?? home.appending(path: ".claude/settings.json"),
            disclaim: Bundle.main.bundleURL.appending(path: "Contents/MacOS/hush-disclaim"))
    }

    let screenWatch = ScreenWatch()

    // WebKit has no guard against a second launch on one folder, so the shell holds a lock and the second launch quits with Chromium's code for that.
    private static var folderLock: Int32 = -1

    private enum FolderLock { case held, taken, unopened }

    private func holdFolder() -> FolderLock {
        try? FileManager.default.createDirectory(at: supportDir, withIntermediateDirectories: true)
        let fd = Darwin.open(supportDir.appending(path: "Hush.lock").path, O_RDWR | O_CREAT | O_CLOEXEC, 0o600)
        guard fd >= 0 else {
            Log.line("FAIL the folder's lock file can't be opened, so this launch moves no store and removes no deleted folder: \(errno)")
            return .unopened
        }
        guard flock(fd, LOCK_EX | LOCK_NB) == 0 else {
            Darwin.close(fd)
            return .taken
        }
        Self.folderLock = fd
        return .held
    }

    func start() -> Int32 {
        Log.line("hush starting, mode \(testing ? "test" : "window")")
        let lock = holdFolder()
        if lock == .taken {
            Log.line("another Hush runs on this folder, so this one quits")
            return 24
        }
        if testing { installTestHooks() }
        do { profile = try settleProfile() } catch {
            Log.line("the profile moved into the guarded folder, and the folder can't be reached, so Hush quits")
            return 78
        }
        if profile.moved { Log.line("profile moved into the guarded folder") }
        if !testing, ProfileBox.ownEntitled, !profile.guarded { Log.line("FAIL profile is outside the guarded folder") }
        NSApp.delegate = self
        makeEngine(lock: lock)
        makeStores()
        wirePageHooks()
        wireExtensions()
        makeAgents()
        makeRuns()
        wireAgents()
        wireNotes()
        loadTabs()
        let status = engine.boot()
        session.flush()
        return status
    }

    private func installTestHooks() {
        Motion.override = false
        NSWindow.stopSheetsMovingWindows()
        NSWindow.stopScreenAdjustments()
        PanelGate.install()
        TestPasteboard.install()
        TestButtons.install()
        MenuGuard.install()
        screenWatch.start()
    }

    private func makeEngine(lock: FolderLock) {
        let dataDir = profile.dir
        let downloads = testing ? supportDir.appending(path: "Downloads")
            : FileManager.default.homeDirectoryForCurrentUser.appending(path: "Downloads")
        engine = HushEngine(config: .init(dataDir: dataDir, extraArgs: options.engineArgs, testing: testing, downloads: downloads,
                                         quitWatch: options.quitWatch,
                                         closeGap: options.closeGap,
                                         guarded: profile.guarded, locked: lock == .held, prints: supportDir.appending(path: "print")))
        engine.delegate = self
        PageMenuGate.presenter = pageMenus
        engine.onDownload = { [weak self] in self?.downloaded($0) }
        engine.onExtensionGrant = { [weak self] profile, ask, window, done in
            guard let self else { return done(false) }
            extensionGrantAsked(ask, profile: profile, window: window, done: done)
        }
        engine.tabHome = { [weak self] popup in
            guard let self else { return nil }
            return popups.first { $0.browser === popup }?.home
        }
        engine.mainHome = { [weak self] browser in
            guard let self, let held = windows.lazy.filter(\.isPrivate).compactMap({ window in
                window.spaceTabs.first { $0.value.browser === browser }?.key
            }).first, let space = spaces.list.first(where: { $0.id == held }) else { return nil }
            return try? await main.tabs(for: space, startTab: false).browser
        }
    }

    private func makeStores() {
        spaces = Spaces(file: supportDir.appending(path: "spaces.json"), engine: engine)
        whatsNew = WhatsNewStore(file: supportDir.appending(path: "changelog.json"))
        zaps = Zaps(file: supportDir.appending(path: "zaps.json"))
        boosts = Boosts(file: supportDir.appending(path: "boosts.json"))
        // The suffix list takes up to 45 ms to parse, so it loads off the main thread before the first page asks for a site.
        Task.detached(priority: .utility) { _ = PublicSuffixList.shared }
        devMode = DevMode(file: supportDir.appending(path: "devmode.json"))
        screenSizes = ScreenSizeStore(file: supportDir.appending(path: "screensizes.json"))
        sites = SiteLog(file: (profile.guarded ? profile.dir.deletingLastPathComponent() : supportDir).appending(path: "sites.json"))
        sharedExtensions = SharedExtensions(file: supportDir.appending(path: "extensions.json"))
        sharedExtensions.onFailure = { [weak self] name, folder in
            guard let self, let space = spaces.spaces(on: folder).first else { return }
            toast?.show("Couldn't add \(name) to \(space.name)", .problem)
        }
    }

    private func wirePageHooks() {
        // The user's CSS can leave a brace open, so the zaps go first and stay whole.
        HushPage.siteCSS = { [weak self] host in
            guard let self else { return nil }
            let parts = [zaps.css(for: host), boosts.css(for: host)].compactMap { $0 }
            return parts.isEmpty ? nil : parts.joined(separator: "\n")
        }
        HushPage.siteJS = { [weak self] host in self?.boosts.js(for: host) }
        HushPage.openPrivately = { [weak self] url, _ in self?.openPrivately(url) }
        // A switch for all Spaces means something only while Spaces sit on more than one profile, and a Remove always leaves every Space.
        HushPage.offersAllSpaces = { [weak self] page, verb, _ in
            guard let self, spaces.profileCount > 1, extensionSpace(of: page) != nil else { return false }
            return verb == .add || verb == .remove
        }
        HushPage.sharingSpaces = { [weak self] page in
            guard let self, let space = extensionSpace(of: page) else { return [] }
            return spaces.sharing(space.id).map(\.name)
        }
        HushPage.extensionAnswered = { [weak self] page, verb, id, name, everywhere in
            guard let self, let space = extensionSpace(of: page) else { return }
            switch verb {
            case .add: extensionAdded(id, name, everywhere: everywhere, in: space.id)
            case .remove: extensionRemoved(id, name, from: space.id)
            case .grant, .update: break
            }
        }
        HushPage.extensionLoaded = { [weak self] page, id, name, folder in
            guard let self, let space = space(of: page) else { return }
            extensionAdded(id, name, everywhere: false, in: space.id, folder: folder)
        }
        HushPage.extensionFilePicked = { [weak self] page, path, done in
            guard let self, let space = space(of: page) else { return done(.didntLoad) }
            Task { done(await self.installPicked(path, in: space)) }
        }
        HushPage.extensionStoreAsked = { [weak self] page, text, done in
            guard let self else { return done(.file(.didntLoad)) }
            Task { done(await self.addFromStore(text, on: page, in: self.space(of: page))) }
        }
        HushPage.waitingUpdates = { [weak self] in self?.extensionUpdates.state.waiting ?? [:] }
        HushPage.waitingAdds = { [weak self] in self?.extensionUpdates.state.added ?? [:] }
        HushPage.updateLine = { [weak self] in self.map { UpdateLine($0.extensionUpdates.state) } ?? .never }
        HushPage.extensionsDeveloper = { [weak self] in self?.sharedExtensions.shares.developer ?? false }
        HushPage.extensionDeveloperSet = { [weak self] on in self?.sharedExtensions.change { $0.developer = on } }
        HushPage.extensionUpdateKept = { [weak self] id in self?.extensionUpdates.keepVersion(id) }
        HushPage.extensionSpaceName = { [weak self] page in self?.extensionSpace(of: page)?.name ?? "" }
        HushPage.storePage = { [weak self] url in url.map { (self?.storeFetch.endpoint ?? StoreEndpoint()).isStore($0) } ?? false }
        HushPage.storeState = { [weak self] page, id in
            self?.storeLine(id, on: page).map { StoreView(title: $0.title, acts: $0.state.acts, note: $0.note) }
        }
        HushPage.storeLoaded = { [weak self] page in if self?.storeFailure?.page === page { self?.storeFailure = nil } }
        HushPage.storeAddClicked = { [weak self] page, id, under in self?.addFromStorePage(id, on: page, under: under) }
        HushPage.storeHome = { [weak self] in self?.storeHome ?? StoreEndpoint().home }
        HushPage.extensionSpaces = { [weak self] page, id in self?.extensionSpaces(id, for: page) ?? ([], false) }
        HushPage.extensionSwitched = { [weak self] page, id, space, on, done in
            guard let self, let target = spaces.list.first(where: { $0.id == space }) else { return done("That Space isn't there.") }
            Task { done(await self.setExtension(id, on: on, in: target)) }
        }
        HushPage.extensionLaterSet = { [weak self] _, id, on in self?.setExtensionLater(id, on: on) }
        HushPage.printFailed = { [weak self] page, reason in
            guard let self else { return }
            (littles.first { $0.page === page }?.toast ?? toast)?.show("Couldn't save the PDF: \(reason)", .problem)
        }
        HushPage.extensionCheckAsked = { [weak self] page, done in
            guard let self else { return done(.failed) }
            guard !page.lent else { return done(.lent) }
            Task { done(await self.checkForExtensionUpdates()) }
        }
        HushPage.extensionUpdateAsked = { [weak self] page, id, done in
            guard let self else { return done(.failed) }
            Task { done(await self.updateExtension(id, on: page)) }
        }
    }

    private func wireExtensions() {
        storeFetch.onChange = { [weak self] in self?.showStoreOffer() }
        extensionUpdates = ExtensionUpdates(file: supportDir.appending(path: "extension-updates.json"), fetch: storeFetch, engine: engine,
                                            shared: sharedExtensions)
        extensionUpdates.folders = { [weak self] in self?.spaces.list.compactMap(\.profile) ?? [] }
        sharedExtensions.fromStore = { [weak self] id in self?.extensionUpdates.fromStore(id) ?? false }
        sharedExtensions.onSettled = { [weak self] profile in self?.extensionUpdates.settled(profile) }
        sharedExtensions.spacesOn = { [weak self] folder in self?.spaces.spaces(on: folder).map(\.id) ?? [] }
        sharedExtensions.holds = { [weak self] id in
            guard let self else { return true }
            return Set(spaces.list.compactMap(\.profile)).contains { self.engine.holdsPackedCopy(of: id, inProfile: $0) }
        }
        spaces.onOpen = { [weak self] profile in
            guard let self else { return }
            sites.fill(spaces.spaces(on: profile.folder).map(\.id), from: profile)
            sharedExtensions.settle(profile)
        }
    }

    private func makeAgents() {
        agents = AgentHost(root: supportDir.appending(path: "tasks"), engine: engine, spaces: spaces, sites: sites,
                           unclaimedAfter: options.unclaimedAfter)
        agents.dialogTimeout = options.dialogTimeout
        agents.awakeFor = options.awakeFor
        agents.workingFor = options.workingFor
        agents.onChange = { [weak self] in
            self?.main.refreshSidebar()
            self?.main.refreshPanel()
            self?.main.refreshAskButton()
            self?.main.refreshClaudePage()
            self?.main.refreshClaudeChrome()
            self?.main.appAsk?.recheck()
        }
        agents.lends.onChange = { [weak self] in
            self?.main.refreshSidebar()
            self?.main.refreshPanel()
            self?.main.refreshAskButton()
            self?.main.refreshDrives()
            self?.showStoreOffer()
        }
    }

    private func makeRuns() {
        runs = ClaudeRuns(root: supportDir.appending(path: "ask"), scripts: supportDir.appending(path: "scripts"),
                          recordings: supportDir.appending(path: "recordings"), file: supportDir.appending(path: "chats.json"), socket: supportDir.appending(path: "control.sock").path, paths: claudePaths, agents: agents)
        main.openPanels = Set(runs.panels.keys)
        main.keptPanels = runs.panels.mapValues { AnswerCard.Kept(draft: $0, scroll: nil) }
        runs.onChange = { [weak self] in
            guard let self else { return }
            main.dropStoppedAsk()
            main.shell?.sidebar.showClaude(main.sidebarBuilder.claudeRows())
            main.refreshPanel()
            main.refreshAskButton()
        }
        runs.onFinish = { [weak self] run in self?.main.runFinished(run) }
        runs.onTurnEnd = { [weak self] tabs in self?.main.leaveAsFound(tabs) }
    }

    private func wireAgents() {
        agents.lends.onNeed = { [weak self] lend in await self?.main.wakeForRead(lend) ?? false }
        agents.lends.onToast = { [weak self] text, kind in self?.main.toast?.show(text, kind) }
        agents.lends.onAsk = { [weak self] lend, summary in
            guard let self, let run = lend.driver else { return }
            if let summary {
                notifier.post(ok: run, question: runs.run(run)?.shownTitle ?? lend.space, summary: summary)
            } else {
                notifier.withdraw(run: run)
            }
        }
        agents.lends.onWaiting = { [weak self] lend in
            guard let self, let run = lend.driver else { return }
            notifier.post(waiting: run, question: runs.run(run)?.shownTitle ?? lend.space)
        }
        agents.lends.userSees = { [weak self] page in
            self?.windows.contains { browser in
                browser.claudeTask == nil && browser.shownPanes.contains { $0 === page } && Self.isFront(browser.window)
            } ?? false
        }
        agents.onAsk = { [weak self] task, space, ask in
            guard let self else { return }
            if let ask { notifier.post(task: task, space: space, ask: ask) } else { notifier.withdraw(task: task) }
            // A chat the user reads right now takes the page beside it the moment its task needs the user.
            if ask != nil { main.claudeNeeds(task: task) }
        }
        agents.onWaiting = { [weak self] task, space in self?.notifier.post(waiting: task, space: space) }
        agents.userSees = { [weak self] name in
            self?.windows.contains { $0.claudeTask == name && Self.isFront($0.window) } ?? false
        }
        agents.onToast = { [weak self] text in self?.main.toast?.show(text, .note) }
    }

    private static func isFront(_ window: NSWindow?) -> Bool {
        window?.isKeyWindow == true || window?.attachedSheet?.isKeyWindow == true
    }

    private func wireNotes() {
        notifier.onClick = { [weak self] target in self?.openNote(target) }
        siteNotes.onPick = { [weak self] note, body in self?.sitePicked(note, body: body) }
        engine.siteNotes.onShow = { [weak self] note in
            guard let self, self.agents?.refuseNote(note) != true else { return }
            self.siteNotes.show(note)
        }
        engine.siteNotes.onClose = { [weak self] key in self?.siteNotes.close(key) }
    }

    private func loadTabs() {
        session.load(backups: supportDir.appending(path: "tab-backups"))
        // A launch saves before the Little windows come back, so the saves keep them from here.
        pendingLittles = SavedLittle.reopen(tabsFile.littles ?? [], spaces: Set(spaces.list.map(\.id)))
        archiveAfter = options.archiveAfter ?? tabsFile.archiveAfter ?? archiveAfter
    }

    private func startControl() {
        // A scenario reads hush.log right after a reply, so a test's reply waits for the lines before it, off the main thread.
        let beforeReply = testing && !options.bench ? Log.finish : {}
        let server = ControlServer(path: supportDir.appending(path: "control.sock").path, agent: claudePaths.agent, napAfter: options.napAfter, beforeReply: beforeReply, handler: { [weak self] request, client in
            guard let self else { return .failed(id: request.id, ControlFailure("quitting", "Hush is quitting")) }
            return await self.handleControl(request, client: client)
        }, clientClosed: { [weak self] client in self?.agents.clientClosed(client) })
        agents.push = { [weak server] data, client in server?.push(data, to: client) }
        do {
            try server.start()
            control = server
            Log.line("control socket at \(server.path)")
        } catch {
            Log.line("control socket failed, agents off: \(error)")
        }
    }

    private func shutdown() {
        guard !arcImport.holdsQuit(then: { [weak self] in self?.shutdown() }) else { return }
        saveTabs()
        usage.save()
        quitting = true
        quitLittles = Dictionary(uniqueKeysWithValues: savedLittles().enumerated().map { ($1.browser, $0) })
        quitPages = spaceTabs.mapValues(\.sessionPages)
        sites?.flush()
        tabSleep.stop()
        archiveTimer?.cancel()
        repeatTimer?.cancel()
        for tabs in everySpaceTabs { tabs.quitting = true }
        control?.stop()
        control = nil
        runs.stopAll()
        main.keepPanels()
        runs.keep()
        agents.suspendAll()
        engine.shutdown()
        if testing { TestPasteboard.release() }
    }

    // MARK: Window

    private func openWindow() {
        NSApp.mainMenu = MainMenu.build(spaces: spaces.list, history: self, extensions: extensionsMenu)
        installAppHooks()
        main.build()
        updater = Updater(dir: supportDir.appending(path: "update"), bundle: Bundle.main.bundleURL, testing: testing, hooks: .init(
            busy: { [weak self] in self?.updateBusy() ?? [] },
            typedAgo: { [weak self] in self?.typedAgo() },
            quit: { NSApp.terminate(nil) },
            changed: { [weak self] in self?.showUpdateItem() }))
        updater.start()
        showWhatsNewCard()
    }

    private func installAppHooks() {
        (NSApp as? HushApplication)?.onAction = { [weak self] action in
            self?.usage.record(action)
            Tracer.note(.command(NSStringFromSelector(action)))
        }
        Tracer.watchSystem()
        (NSApp as? HushApplication)?.onFlagsChanged = { [weak self] event in
            if !event.modifierFlags.contains(.control) { self?.windows.forEach { $0.endSwitch(commit: true) } }
        }
        // Hush's menu had the key before the page, so the shown Space's extensions hear it last.
        (NSApp as? HushApplication)?.onKeyBack = { [weak self] event in
            guard let self, let page = acting.page, let browser = acting.shownBrowser else { return false }
            return browser.runExtensionKey(event, passedOnBy: page)
        }
        NotificationCenter.default.addObserver(forName: NSApplication.didResignActiveNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.windows.forEach { $0.endSwitch(commit: false) } }
        }
    }

    // MARK: Updates

    // What a restart would end or lose. An agent's task and a lent tab die with the control socket.
    func updateBusy() -> [String] {
        var reasons: [String] = []
        if !agents.live.isEmpty { reasons.append("an agent task is open") }
        if !agents.lends.all.isEmpty { reasons.append("a tab is lent to an agent") }
        if runs.all.contains(where: \.busy) { reasons.append("Ask Claude is answering") }
        if downloads.rows.contains(where: { $0.state == .running }) { reasons.append("a download is running") }
        if engine.pages.contains(where: \.isAudible) { reasons.append("a page is playing sound") }
        if engine.pages.contains(where: { $0.mediaPlaying == true }) { reasons.append("a page is playing media") }
        if pipMade?.isShown == true { reasons.append("Picture in Picture is open") }
        if main.capture != nil { reasons.append("a page capture is open") }
        if main.fullScreen?.page != nil { reasons.append("a page is in full screen") }
        if !popups.isEmpty { reasons.append("a pop-up window is open") }
        if !privateWindows.isEmpty { reasons.append("a private window is open") }
        if main.linkPeek != nil { reasons.append("a Peek is open") }
        return reasons
    }

    // A page that moved to another address or went to sleep no longer holds the text.
    private func typedAgo() -> Double? {
        let now = ProcessInfo.processInfo.systemUptime
        return engine.pages.compactMap { page -> Double? in
            guard let typed = page.typed, !page.asleep, page.url == typed.url else { return nil }
            return now - typed.at
        }.min()
    }

    private func showUpdateItem() {
        let menu = NSApp.mainMenu?.items.first?.submenu
        menu?.items.first { $0.action == #selector(restartToUpdate(_:)) }?.isHidden = updater.waiting == nil
    }

    // The user asked for the restart, so nothing that is running holds it back.
    @objc func restartToUpdate(_ sender: Any?) {
        updater.apply(.front)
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

    // A second press can come seconds after the first, so the ask and its note last long enough to notice, read and press.
    static let quitAsk: TimeInterval = 4

    // Cmd+Q sits next to Cmd+W and ends agent tasks and downloads, so the key asks for a second press the way Chrome's Warn Before Quitting does.
    func quitKey(_ event: NSEvent, toast: Toast?) -> Bool {
        guard event.type == .keyDown, event.charactersIgnoringModifiers?.lowercased() == "q",
              event.modifierFlags.intersection([.command, .shift, .option, .control]) == .command, let toast else { return false }
        let now = ProcessInfo.processInfo.systemUptime
        guard now >= quitArmed else { return false }
        quitArmed = now + Self.quitAsk
        toast.show("Press ⌘Q again to quit", .note, seconds: Self.quitAsk)
        Log.line("quit asks for a second press")
        return true
    }

    @objc func showMainWindow(_ sender: Any?) {
        guard let win = main.window as? HushWindow else { return }
        if win.isMiniaturized { win.deminiaturize(nil) }
        Log.line("main window shown")
        if testing {
            win.orderFrontRegardless()
            standInKey(win)
        } else {
            win.makeKeyAndOrderFront(nil)
            NSApp.activate()
        }
    }

    // MARK: Tabs
















    func scheduleSave() { session.schedule() }

    func saveTabs() { session.save() }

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

    private func collectTabs() {
        for (id, tabs) in spaceTabs { tabsFile.spaces[id] = tabs.saved }
        let tiles = main.favoriteTiles
        session.keepFavorites(tiles.map(\.id))
        favoriteIcons.keep(Dictionary(tiles.compactMap { tile in spaceTabs[tile.home.id]?.icons[tile.id].map { (tile.id, $0) } }, uniquingKeysWith: { first, _ in first }),
                           favorites: Set(tiles.map(\.id)))
        if let current = main.current { tabsFile.active = current.space.id }
        // A full-screen frame is the whole display, so the frame from before full screen stays saved.
        if let window = main.window, !window.styleMask.contains(.fullScreen) { tabsFile.window = WindowFrame(window.frame) }
        // A quit closes every Little window before the engine names their closed windows, so the list stays as the quit's first save left it.
        if !quitting {
            let kept = savedLittles().map(\.little) + pendingLittles
            tabsFile.littles = kept.isEmpty ? nil : kept
        }
    }


    // MARK: Copy URL









    // MARK: Zoom





    // MARK: Opening URLs

    func openExternal(_ urls: [URL]) {
        guard ready else { return pendingURLs += urls }
        Task {
            var shows: NSWindow?
            for url in urls {
                let little = main.current.map { linkOpensLittle(url, from: $0.space.id) } ?? false
                shows = await (little ? openLittle(url)?.window : main.openURL(url)) ?? shows
            }
            guard !testing, let shows else { return }
            shows.makeKeyAndOrderFront(nil)
            NSApp.activate()
        }
    }

    var littleLinks: Bool { tabsFile.littleLinks ?? false }

    // With the switch on, a link no Space's sites claim is a quick look, so it opens in a Little window instead of adding a tab.
    private func linkOpensLittle(_ url: URL, from space: String) -> Bool {
        littleLinks && LinkRouter.matched(url, in: spaces.list, current: space) == nil
    }













    // MARK: Menu actions




    // MARK: NSApplicationDelegate

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        Log.line("terminate requested")
        // A build that waits at the user's quit goes in on the way out, and Hush stays quit.
        if updater?.waiting != nil, updater.applying == false { updater.apply(.none) }
        shutdown()
        return .terminateCancel
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        true
    }

    // A Little window or the PiP panel counts as a visible window, so the flag can't say whether the main window shows.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        guard let window = main.window, !window.isVisible else { return true }
        showMainWindow(nil)
        return false
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        openExternal(urls)
    }

    // Handoff gives the Dock's From iPhone page to the default browser only when it takes NSUserActivityTypeBrowsingWeb (Info.plist),
    // and Hush opens it the way it opens a link from another app.
    func application(_ application: NSApplication, willContinueUserActivityWithType userActivityType: String) -> Bool {
        userActivityType == NSUserActivityTypeBrowsingWeb
    }

    func application(_ application: NSApplication, continue userActivity: NSUserActivity,
                     restorationHandler: @escaping ([any NSUserActivityRestoring]) -> Void) -> Bool {
        guard userActivity.activityType == NSUserActivityTypeBrowsingWeb, let url = userActivity.webpageURL,
              ["http", "https"].contains(url.scheme?.lowercased() ?? "") else {
            Log.line("handoff: turned down an activity with no web page")
            return false
        }
        Log.line("handoff: a page came from another device")
        openExternal([url])
        return true
    }
}

extension AppController: NSMenuItemValidation {}

extension AppController: NSMenuDelegate {
    func menuNeedsUpdate(_ menu: NSMenu) {
        acting.menuNeedsUpdate(menu)
    }
}

extension AppController: HushEngineDelegate {
    func engineStarted(_ engine: HushEngine) {
        Task {
            let first = tabsFile.active.flatMap { spaces.find($0) } ?? spaces.general
            do {
                // A link for a Little window adds no tab, so only links that become tabs replace the start tab.
                let fromLink = pendingURLs.contains { !linkOpensLittle($0, from: first.id) }
                // The engine needs about 60 ms off the main thread before the first page can draw, so the window is built during it.
                _ = try await main.tabs(for: first, startTab: !fromLink) { [self] in
                    await turn()
                    openWindow()
                    await turn()
                }
                await main.activate(first, startTab: !fromLink)
                ready = true
                armArchive()
                main.armRepeats()
                startControl()
                let waiting = pendingURLs
                pendingURLs = []
                // A link that started Hush shows in front, so the Little windows that come back don't take focus from it.
                Task { await reopenLittles(focus: waiting.isEmpty && options.afterUpdate == nil) }
                if !waiting.isEmpty { openExternal(waiting) }
            } catch is CancellationError {
                Log.line("the launch stopped at a quit before the first Space opened")
            } catch {
                Log.line("FAIL the \(first.name) profile failed to load: \(error)")
                shutdown()
            }
        }
    }

    // A page in the shown Space opens nearly every popup, so a popup on the shown Space's profile belongs to it.
    func engine(_ engine: HushEngine, didOpenPopup browser: HushBrowser) {
        let popup = PopupWindow(browser: browser, offscreen: testing)
        let owner = acting
        let shown = (owner.guest?.tabs ?? owner.current).flatMap { $0.browser.profile === browser.profile ? $0.space.id : nil }
        popup.space = shown ?? everySpaceTabs.first { $0.browser.profile === browser.profile }?.space.id
        // Private windows share a profile, so the opener's own browser is the only reliable home.
        popup.home = browser.opener.flatMap { opener in everySpaceTabs.first { $0.browser === opener }?.browser }
            ?? (owner.guest?.tabs ?? owner.current).flatMap { $0.browser.profile === browser.profile ? $0.browser : nil }
            ?? everySpaceTabs.first { $0.browser.profile === browser.profile }?.browser
        popups.append(popup)
    }

    func engine(_ engine: HushEngine, didClose browser: HushBrowser, restoration: Int?) {
        if let space = quitPages.keys.first(where: { spaceTabs[$0]?.browser === browser }) { return keepSession(space, window: restoration) }
        if let index = quitLittles.removeValue(forKey: browser.windowID) { keepLittle(index, window: restoration) }
        if let index = littles.firstIndex(where: { $0.browser === browser }) { return littles.remove(at: index).browserClosed() }
        guard let index = popups.firstIndex(where: { $0.browser === browser }) else { return }
        popups.remove(at: index).browserClosed()
    }
}

extension AppController {
    // The engine names a closed window only once it has closed, which at a quit comes after the tabs were saved.
    private func keepSession(_ space: String, window: Int?) {
        guard let pages = quitPages.removeValue(forKey: space), pages.contains(where: { $0.tab != nil }) else { return }
        guard let window, window > 0 else { return Log.line("the engine named no window for \(space)'s \(pages.count) pages, so they load fresh") }
        tabsFile.sessions = (tabsFile.sessions ?? [:]).merging([space: SavedSession(window: window, pages: pages)]) { _, new in new }
        session.write(kept: "kept \(pages.count) \(space) pages for the next launch")
    }

    private func keepLittle(_ index: Int, window: Int?) {
        guard var kept = tabsFile.littles, kept.indices.contains(index) else { return }
        guard let window, window > 0 else { return Log.line("the engine named no window for Little window \(index + 1), so it comes back at its address") }
        kept[index].window = window
        tabsFile.littles = kept
        session.write(kept: "kept Little window \(index + 1) for the next launch")
    }
}

extension AppController: PagePiPPresenter {
    func pipShown(_ page: HushPage) { pipWindow.show(page, near: main.window?.screen) }
    func pipChanged(_ page: HushPage) { pipMade?.refresh(page) }
    func pipEnded(_ page: HushPage) { pipMade?.hide(page) }

    // Back to Tab shows the video's tab in its own Space, and the video plays on in the page.
    func pipBack(_ page: HushPage) {
        let owner = windows.lazy.compactMap { window in
            window.spaceTabs.lazy.compactMap { entry in entry.value.id(of: page).map { (window, entry.key, $0) } }.first
        }.first
        guard let (window, spaceID, id) = owner else { return page.endPiP(stopPlayback: false) }
        Task {
            await window.showTab(id, in: spaceID)
            page.endPiP(stopPlayback: false)
            window.comeForward()
        }
    }
}

extension AppController: ArcImportHost {
    var toast: Toast? { main.toast }
    var askFree: Bool { main.askFree }
    var spaceTabs: [String: SpaceTabs] { main.spaceTabs }
    func share(_ list: TabList, of space: String) { shareShelf(space, list: list.shared, from: main) }
    func showAsk(_ ask: Ask, reply: @escaping (String?) -> Void) { main.showAsk(ask, reply: reply) }
    func refreshSidebar() { refreshSidebars() }
}
