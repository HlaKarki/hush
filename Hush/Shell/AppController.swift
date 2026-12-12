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
        // hush-update reopens Hush the way it was, so a Hush that was behind or hidden opens without taking the front.
        var afterUpdate: UpdatePolicy.Relaunch?
    }

    let options: Options
    private(set) var main: BrowserWindow!
    // The main window holds the state below until each caller reads its own window.
    private(set) var window: NSWindow? { get { main.window } set { main.window = newValue } }
    private(set) var addressField: NSTextField? { get { main.addressField } set { main.addressField = newValue } }
    private(set) var shell: ShellView? { get { main.shell } set { main.shell = newValue } }
    private var lights: WindowLights? { get { main.lights } set { main.lights = newValue } }
    private(set) var stage: PageStage? { get { main.stage } set { main.stage = newValue } }
    var findWasShown: Bool { get { main.findWasShown } set { main.findWasShown = newValue } }
    var claudeChromeHidden: Bool { get { main.claudeChromeHidden } set { main.claudeChromeHidden = newValue } }
    private(set) var cardDialog: CardDialog? { get { main.cardDialog } set { main.cardDialog = newValue } }
    private(set) var appAsk: AppAsk? { get { main.appAsk } set { main.appAsk = newValue } }
    var recordingLater: Later<RecordingView>? { get { main.recordingLater } set { main.recordingLater = newValue } }
    var page: HushPage? { get { main.page } set { main.page = newValue } }
    var shownPanes: [HushPage] { get { main.shownPanes } set { main.shownPanes = newValue } }
    var panesPending: Bool { get { main.panesPending } set { main.panesPending = newValue } }
    var syncedAddress: String? { get { main.syncedAddress } set { main.syncedAddress = newValue } }
    var spaceTabs: [String: SpaceTabs] { get { main.spaceTabs } set { main.spaceTabs = newValue } }
    var opening: [String: Task<SpaceTabs, Error>] { get { main.opening } set { main.opening = newValue } }
    var current: SpaceTabs? { get { main.current } set { main.current = newValue } }
    var guest: (tabs: SpaceTabs, id: String)? { get { main.guest } set { main.guest = newValue } }
    var wantedGuest: String? { get { main.wantedGuest } set { main.wantedGuest = newValue } }
    var wanted: String? { get { main.wanted } set { main.wanted = newValue } }
    private var sidebarRefreshQueued: Bool { get { main.sidebarRefreshQueued } set { main.sidebarRefreshQueued = newValue } }
    var swipe: AppController.Swipe? { get { main.swipe } set { main.swipe = newValue } }
    var previewSpace: Space? { get { main.previewSpace } set { main.previewSpace = newValue } }
    var committing: String? { get { main.committing } set { main.committing = newValue } }
    var sidebarBuilder: SidebarModelBuilder { get { main.sidebarBuilder } set { main.sidebarBuilder = newValue } }
    private(set) var commandBar: CommandBar? { get { main.commandBar } set { main.commandBar = newValue } }
    var barJob: BarJob { get { main.barJob } set { main.barJob = newValue } }
    var keptBar: CommandBar.Kept? { get { main.keptBar } set { main.keptBar = newValue } }
    var barCommands: [MenuCommands.Entry] { get { main.barCommands } set { main.barCommands = newValue } }
    var barPages: [String: String] { get { main.barPages } set { main.barPages = newValue } }
    var barClosed: [Command] { get { main.barClosed } set { main.barClosed = newValue } }
    var barSites: [SearchSite] { get { main.barSites } set { main.barSites = newValue } }
    var cardLater: Later<AnswerCard>? { get { main.cardLater } set { main.cardLater = newValue } }
    var looseChat: String? { get { main.looseChat } set { main.looseChat = newValue } }
    var historyShown: Bool { get { main.historyShown } set { main.historyShown = newValue } }
    var panelKey: String? { get { main.panelKey } set { main.panelKey = newValue } }
    var sidebarHide: Timer? { get { main.sidebarHide } set { main.sidebarHide = newValue } }
    private var shownTileHomes: Set<String> { get { main.shownTileHomes } set { main.shownTileHomes = newValue } }
    private(set) var toast: Toast? { get { main.toast } set { main.toast = newValue } }
    var emptyLater: Later<EmptyCard>? { get { main.emptyLater } set { main.emptyLater = newValue } }
    var noteUnderBar: Bool { get { main.noteUnderBar } set { main.noteUnderBar = newValue } }
    private(set) var switcherView: TabSwitcherView? { get { main.switcherView } set { main.switcherView = newValue } }
    private(set) var splitDropView: SplitDropView? { get { main.splitDropView } set { main.splitDropView = newValue } }
    var findLater: Later<FindBar>? { get { main.findLater } set { main.findLater = newValue } }
    var findPage: HushPage? { get { main.findPage } set { main.findPage = newValue } }
    var findAsk: Int { get { main.findAsk } set { main.findAsk = newValue } }
    var boosting: String? { get { main.boosting } set { main.boosting = newValue } }
    var boostPage: HushPage? { get { main.boostPage } set { main.boostPage = newValue } }
    var zap: ZapSession? { get { main.zap } set { main.zap = newValue } }
    var capture: CaptureSession? { get { main.capture } set { main.capture = newValue } }
    var peekLater: Later<LinkPeekView>? { get { main.peekLater } set { main.peekLater = newValue } }
    var linkPeek: LinkPeek? { get { main.linkPeek } set { main.linkPeek = newValue } }
    var switcher: TabSwitcher? { get { main.switcher } set { main.switcher = newValue } }
    var switches: Int { get { main.switches } set { main.switches = newValue } }
    var switchAsked: [HushPage] { get { main.switchAsked } set { main.switchAsked = newValue } }
    var recentTabs: RecentTabs { get { main.recentTabs } set { main.recentTabs = newValue } }
    private(set) var permissionPrompt: PermissionPrompt? { get { main.permissionPrompt } set { main.permissionPrompt = newValue } }
    var pageClick: (page: HushPage, point: NSPoint, at: TimeInterval)? { get { main.pageClick } set { main.pageClick = newValue } }
    private(set) var fullScreen: FullScreenMode? { get { main.fullScreen } set { main.fullScreen = newValue } }
    private(set) var extensionPopups: ExtensionPopups? { get { main.extensionPopups } set { main.extensionPopups = newValue } }
    var claudeTask: String? { get { main.claudeTask } set { main.claudeTask = newValue } }
    private var frontLater: DispatchWorkItem? { get { main.frontLater } set { main.frontLater = newValue } }
    var pagingForward: Bool? { get { main.pagingForward } set { main.pagingForward = newValue } }
    private(set) var engine: HushEngine!
    private(set) var spaces: Spaces!
    var devMode: DevMode?
    private(set) var agents: AgentHost!
    private(set) var sites: SiteLog!
    private(set) var runs: ClaudeRuns!
    private(set) var updater: Updater!
    private(set) lazy var notifier = Notifier(testing: testing)
    private lazy var siteNotes = SiteNotes(notifier: notifier)
    // A site may bring its page forward only right after the user picked its banner, so no page takes the front by itself.
    var sitePick: (profile: HushProfile?, at: TimeInterval)?
    private(set) lazy var opener = FileOpener(testing: testing)
    var downloads = DownloadList()
    var pageHost: NSView? { stage?.pageHost }
    // The task page in the card, and what the toolbar reads while it shows.
    private var claudeShownPage: HushPage? { claudeTask.flatMap { agents.live[$0] }?.window.shown }
    private var displayPage: HushPage? { claudeShownPage ?? page }
    var recordingView: RecordingView? { recordingLater?.made }
    private(set) var popups: [PopupWindow] = []
    var littles: [LittleWindow] = []
    var littleCount = 0
    private var control: ControlServer?
    func tabID(of page: HushPage) -> String? { spaceTabs.values.lazy.compactMap { $0.id(of: page) }.first }
    // Each Space's pages when the quit began, since they close before the engine names the window that held them.
    private var quitPages: [String: [SessionPage]] = [:]
    private(set) var quitting = false
    // Each saved Little window's place in tabs.json by its browser, so the engine's id for its closed window lands on its entry.
    private var quitLittles: [String: Int] = [:]
    // A save rewrites tabs.json whole, so it keeps the Little windows a launch hasn't brought back yet and the ones an import brought for the next launch.
    var pendingLittles: [SavedLittle] = []
    private lazy var favoriteIcons = FavoriteIcons(folder: supportDir.appending(path: "favorite-icons"))
    private lazy var session = SessionStore(url: supportDir.appending(path: "tabs.json")) { [unowned self] in collectTabs() }
    var tabsFile: TabsFile {
        get { session.file }
        _modify { yield &session.file }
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
            ("panel", cardLater?.made != nil), ("find", findLater?.made != nil), ("peek", peekLater?.made != nil),
            ("recording", recordingLater?.made != nil), ("empty", emptyLater?.made != nil), ("permission", permissionPrompt?.built == true),
            ("devBar", shell?.devBar.made != nil), ("crash", stage?.cover.made != nil), ("hung", stage?.hangPrompt.made != nil),
            ("pick", stage?.pick.made != nil), ("boost", stage?.drawer.made != nil), ("pip", pipMade != nil),
        ]
        return made.filter(\.1).map(\.0)
    }
    var answerCard: AnswerCard? { cardLater?.made }
    var openPanels: Set<String> = []
    var keptPanels: [String: AnswerCard.Kept] = [:]
    // The tabs a chat's read woke, until the user shows one or its turn ends.
    let readWoke = NSHashTable<HushPage>.weakObjects()
    // The tabs a read gave their first page, each with the address and title it had before, so the turn's end can put it back.
    var readMade: [String: FirstPage] = [:]

    struct FirstPage {
        let url: String
        let title: String
        weak var page: HushPage?
    }
    var loadWaits: [LoadWait] = []
    // The tab Add Split View opened the command bar for, until the bar closes.
    // What Return in the open bar does: a new tab, a tab beside this tab's split, a new tab in this folder, or a tab for the shown chat.
    enum BarJob: Equatable {
        case tab, split(String), folder(String), chat
    }
    var splitAnchor: String? { if case .split(let anchor) = barJob { anchor } else { nil } }
    var barFolder: String? { if case .folder(let id) = barJob { id } else { nil } }
    var commandIcons: [String: NSImage] = [:]
    // The bar asks again on every keystroke, so one lookup per address serves every row waiting on it.
    var iconWaiters: [String: [(NSImage) -> Void]] = [:]
    var findBar: FindBar? { findLater?.made }
    private(set) var zaps: Zaps!
    private(set) var boosts: Boosts!
    private(set) var sharedExtensions: SharedExtensions!
    private(set) var extensionUpdates: ExtensionUpdates!
    // Nothing checks a store file's signature, so only a test instance may take it from another server.
    private(set) lazy var storeFetch = StoreFetch(endpoint: testing ? options.store.map(StoreEndpoint.init(base:)) : StoreEndpoint(),
                                                  folder: supportDir.appending(path: "store-downloads"))
    var emptyCard: EmptyCard? { emptyLater?.made }
    var linkPeekView: LinkPeekView? { peekLater?.made }
    // Claude's ask about the user's Spaces waits here, so the chat that asked and the page's prompt can each show it in turn.
    var waitingAsk: (ask: ClaudeAsk, answer: (Bool?) -> Void)?
    private(set) lazy var pageMenus = PageMenus(testing: testing)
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
        self?.spaceTabs.values.lazy.compactMap { tabs in tabs.id(of: page).map { tabs.list.isPinned($0) } }.first == true ? .kept : .open
    }

    init(options: Options) {
        self.options = options
        super.init()
        main = BrowserWindow(app: self, kind: .main)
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
            guard let self, let space = popups.first(where: { $0.browser === popup })?.space else { return nil }
            return spaceTabs[space]?.browser
        }
    }

    private func makeStores() {
        spaces = Spaces(file: supportDir.appending(path: "spaces.json"), engine: engine)
        zaps = Zaps(file: supportDir.appending(path: "zaps.json"))
        boosts = Boosts(file: supportDir.appending(path: "boosts.json"))
        // The suffix list takes up to 45 ms to parse, so it loads off the main thread before the first page asks for a site.
        Task.detached(priority: .utility) { _ = PublicSuffixList.shared }
        devMode = DevMode(file: supportDir.appending(path: "devmode.json"))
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
        HushPage.openPrivately = { [weak self] url, page in
            guard let self else { return }
            let space = littles.first { $0.page === page }?.space.id
            Task { await self.openLittle(url, privately: true, in: space) }
        }
        // A switch for all Spaces means something only while Spaces sit on more than one profile.
        HushPage.offersAllSpaces = { [weak self] page, verb, id in
            guard let self, spaces.profileCount > 1, space(of: page) != nil else { return false }
            return verb == .add || sharedExtensions.shares.isShared(id)
        }
        HushPage.sharingSpaces = { [weak self] page in
            guard let self, let space = space(of: page) else { return [] }
            return spaces.sharing(space.id).map(\.name)
        }
        HushPage.extensionAnswered = { [weak self] page, verb, id, name, everywhere in
            guard let self, let space = space(of: page) else { return }
            switch verb {
            case .add: extensionAdded(id, name, everywhere: everywhere, in: space.id)
            case .remove: extensionRemoved(id, name, everywhere: everywhere, from: space.id)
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
            self?.refreshSidebar()
            self?.refreshPanel()
            self?.refreshAskButton()
            self?.refreshClaudePage()
            self?.refreshClaudeChrome()
        }
        agents.lends.onChange = { [weak self] in
            self?.refreshSidebar()
            self?.refreshDrives()
            self?.showStoreOffer()
        }
    }

    private func makeRuns() {
        runs = ClaudeRuns(root: supportDir.appending(path: "ask"), scripts: supportDir.appending(path: "scripts"),
                          recordings: supportDir.appending(path: "recordings"), file: supportDir.appending(path: "chats.json"), socket: supportDir.appending(path: "control.sock").path, paths: claudePaths, agents: agents)
        openPanels = Set(runs.panels.keys)
        keptPanels = runs.panels.mapValues { AnswerCard.Kept(draft: $0, scroll: nil) }
        runs.onChange = { [weak self] in
            guard let self else { return }
            dropStoppedAsk()
            shell?.sidebar.showClaude(sidebarBuilder.claudeRows())
            refreshPanel()
            refreshAskButton()
        }
        runs.onFinish = { [weak self] run in self?.runFinished(run) }
        runs.onTurnEnd = { [weak self] tabs in self?.leaveAsFound(tabs) }
    }

    private func wireAgents() {
        agents.lends.onNeed = { [weak self] lend in await self?.wakeForRead(lend) ?? false }
        agents.lends.onToast = { [weak self] text, kind in self?.toast?.show(text, kind) }
        agents.lends.onAsk = { [weak self] lend, summary in
            guard let self, let run = lend.driver else { return }
            if let summary {
                notifier.post(ok: run, question: runs.run(run)?.shownTitle ?? lend.space, summary: summary)
            } else {
                notifier.withdraw(run: run)
            }
        }
        agents.onAsk = { [weak self] task, space, ask in
            guard let self else { return }
            if let ask { notifier.post(task: task, space: space, ask: ask) } else { notifier.withdraw(task: task) }
            // A chat the user reads right now takes the page beside it the moment its task needs the user.
            if ask != nil { claudeNeeds(task: task) }
        }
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
        let server = ControlServer(path: supportDir.appending(path: "control.sock").path, handler: { [weak self] request, client in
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
        for tabs in spaceTabs.values { tabs.quitting = true }
        control?.stop()
        control = nil
        runs.stopAll()
        keepPanels()
        runs.keep()
        agents.suspendAll()
        engine.shutdown()
        if testing { TestPasteboard.release() }
    }

    // MARK: Window

    private func openWindow() {
        NSApp.mainMenu = MainMenu.build(spaces: spaces.list, history: self)
        let win = makeWindow()
        let field = makeAddressField()
        let toolbar = ToolbarView(addressField: field)
        toolbar.onHistoryMenu = { [weak self] forward in self?.historyMenu(forward: forward) }
        let sidebar = SidebarView()
        sidebar.actions = self
        let root = ShellView(sidebar: sidebar, toolbar: toolbar)
        root.onPointer = { [weak self] point in self?.sidebarPointer(point) }
        root.onDockMoved = { [weak self] in
            guard let bar = self?.commandBar, !bar.isHidden else { return }
            bar.needsLayout = true
        }
        root.onSidebarResized = { [weak self] width in self?.sidebarResized(width) }
        if let width = tabsFile.sidebarWidth { root.resizeSidebar(CGFloat(width)) }
        let bar = makeCommandBar(root: root)
        let panel = makeAnswerCard(root: root)
        let note = makeOverlays(root: root, win: win)
        makeStage(root: root, win: win, note: note)
        root.addSubview(panel.slot)
        // Hush's own questions cover the whole window, so the ask goes on last and sits over the command bar.
        let asks = AppAsk(window: win)
        asks.onAnswered = { [weak self] in self?.focusPage() }
        appAsk = asks
        for overlay in [bar, asks.view] as [NSView] {
            root.addSubview(overlay)
            overlay.pin(to: root)
        }
        commandBar = bar
        tintPanels(root.tint)
        root.onTint = { [weak self] tint, blend in self?.tintPanels(tint, blend: blend) }
        bar.toast = toast
        // Undo can bring a tab back while the bar shows over the empty card, so the bar closes before the toast acts.
        toast?.willAct = { [weak self] in self?.closeCommandBar() }
        cardLater = panel
        win.contentView = root
        shell = root
        window = win
        for name in [NSWindow.didBecomeKeyNotification, NSWindow.didResignKeyNotification, NSWindow.didMoveNotification, NSWindow.didResizeNotification] {
            NotificationCenter.default.addObserver(forName: name, object: win, queue: nil) { [weak self] _ in
                MainActor.assumeIsolated { self?.settleFront() }
            }
        }
        // Chats come back from the last launch, so the button knows which of them needs the user before any of them changes.
        refreshAskButton()
        wireWindowEvents(win: win, root: root, bar: bar)
        wireExtensionBar(toolbar)
        showAtLaunch(win, focus: sidebar)
    }

    private func makeWindow() -> HushWindow {
        let win = HushWindow(
            contentRect: Self.firstFrame,
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        win.title = "Hush"
        win.titleVisibility = .hidden
        win.titlebarAppearsTransparent = true
        win.minSize = NSSize(width: 640, height: 420)
        win.isReleasedWhenClosed = false
        lights = WindowLights(window: win, row: ToolbarView.height / 2)
        win.center()
        if let saved = tabsFile.window,
           let frame = WindowPlacement.frame(saved: saved.rect, screens: NSScreen.screens.map(\.visibleFrame), minimum: win.minSize) {
            win.setFrame(frame, display: false)
        }
        return win
    }

    private func makeAddressField() -> AddressField {
        let field = AddressField(string: "")
        field.onFocus = { [weak self] in self?.editAddress() }
        syncedAddress = field.stringValue
        field.placeholderString = "Search or enter address"
        field.target = self
        field.action = #selector(addressEntered(_:))
        field.delegate = self
        // A text field also fires its action when editing ends, so clicking into the page would reload it.
        field.cell?.sendsActionOnEndEditing = false
        addressField = field
        return field
    }

    private func makeCommandBar(root: ShellView) -> CommandBar {
        let bar = CommandBar()
        bar.isHidden = true
        bar.pageCard = root.card
        bar.onText = { [weak self] text, preventInline in self?.suggest(text, preventInline: preventInline) }
        bar.onChoose = { [weak self] row, text in self?.choose(row, typed: text) }
        bar.onClose = { [weak self] in self?.closeCommandBar() }
        bar.onTile = { [weak self] id in
            self?.closeCommandBar()
            self?.pick(id)
        }
        bar.onRemove = { [weak self] row in self?.removeSuggestion(row) }
        bar.loadIcon = { [weak self] row, done in self?.commandIcon(row, done) }
        bar.siteFor = { [weak self] keyword in self?.barSites.first { $0.keyword == keyword } }
        bar.actionsFor = { [weak self] row in self?.barActions(row) ?? [] }
        bar.onAction = { [weak self] kind, row in self?.barAction(kind, row) }
        bar.onBlocked = { [weak self] reason in self?.toast?.show(reason, .note) }
        return bar
    }

    private func makeAnswerCard(root: ShellView) -> Later<AnswerCard> {
        return Later<AnswerCard>({ [weak self] in
            let card = AnswerCard()
            card.onSend = { [weak self, weak card] text in
                guard let self, let card else { return }
                if let name = card.run { followUp(name, text: text) } else { startChat(text) }
                keepPanels()
            }
            card.onDraft = { [weak self] in self?.keepPanels() }
            card.onAddTab = { [weak self] in self?.addChatTab() }
            card.chipRow.onRemove = { [weak self] id in self?.removeFromChat(id) }
            card.onLink = { [weak self] url in self?.openFromAnswer(url) }
            card.onPickModel = { [weak self, weak card] model in
                guard let self else { return }
                if let name = card?.run { return runs.pick(model: model, for: name) }
                runs.pickForNewChats(model: model)
                refreshPanel()
            }
            card.onPickEffort = { [weak self, weak card] effort in
                guard let self else { return }
                if let name = card?.run { return runs.pick(effort: effort, for: name) }
                runs.pickForNewChats(effort: effort)
                refreshPanel()
            }
            card.onClose = { [weak self] in self?.closeAnswer() }
            card.onAskAnswer = { [weak self] allowed in self?.answerAsk(allowed) }
            card.onNewChat = { [weak self] in self?.newChat() }
            card.onHistory = { [weak self] in self?.toggleHistory() }
            card.onHistoryClose = { [weak self] in self?.closeHistory() }
            card.onClearChats = { [weak self] in self?.clearChats() }
            card.onOpenChat = { [weak self] name in self?.agentClicked(name, fromHistory: true) }
            card.onLeave = { [weak self] in self?.leavePanel() }
            card.onStop = { [weak self, weak card] in
                guard let name = card?.run else { return }
                self?.runs.stop(name)
            }
            card.onRetry = { [weak self, weak card] in
                guard let name = card?.run else { return }
                self?.retry(name)
            }
            card.onShowPage = { [weak self, weak card] in
                guard let self, let name = card?.run, let task = agentTask(name) else { return }
                showClaudePage(task: task)
            }
            card.onNeedsDone = { [weak self, weak card] in
                guard let self, let name = card?.run, let task = runs.tasks(of: name).first(where: { $0.ask != nil }) else { return }
                agents.answer(task, yes: true)
            }
            card.onNeedsCancel = { [weak self, weak card] in
                guard let self, let name = card?.run, let task = runs.tasks(of: name).first(where: { $0.ask != nil }) else { return }
                agents.answer(task, yes: false)
            }
            card.onOriginNote = { [weak self, weak card] in
                guard let self, let name = card?.run, let note = card?.originNote.shown else { return }
                switch note {
                case .closed: reopenOrigin(name)
                case .elsewhere: showChatTab(name)
                }
            }
            card.onNeedsShowPage = { [weak self, weak card] in
                guard let self, let name = card?.run, let task = runs.tasks(of: name).first(where: { $0.ask != nil }) else { return }
                showClaudePage(task: task.record.name)
            }
            card.panel.spaceTint = self?.shell?.tint
            return card
        }, placed: { [weak root] card in root?.dock(card) })
    }

    private func makeOverlays(root: ShellView, win: HushWindow) -> Toast {
        let overCard = { [weak card = root.card] (view: NSView) in
            if let card { view.pin(to: card) }
        }
        let peek = Later<LinkPeekView>({ [weak self] in
            let peek = LinkPeekView()
            peek.layer?.cornerRadius = 10
            peek.onClose = { [weak self] in self?.closePeek("click", fade: true) }
            peek.onExpand = { [weak self] in self?.movePeek(grow: true) }
            return peek
        }, placed: overCard)
        root.addSubview(peek.slot)
        peekLater = peek
        // A page can ask something while the user reads the recording, so the recording goes in under the dialog.
        let recording = Later<RecordingView>({ [weak self] in
            let recording = RecordingView()
            recording.onClose = { [weak self] in self?.closeRecording() }
            return recording
        }, placed: overCard)
        root.addSubview(recording.slot)
        recordingLater = recording
        // The dialog covers the Peek too, so a Peek's page asks over it.
        let dialogs = CardDialog(window: win)
        root.addSubview(dialogs.view)
        dialogs.view.pin(to: root.card)
        dialogs.onAnswered = { [weak self] in self?.focusPage() }
        dialogs.keyboardTaken = { [weak self] in self?.appAsk?.showing != nil }
        cardDialog = dialogs
        let find = Later<FindBar>({ [weak self] in
            let find = FindBar()
            find.isHidden = true
            find.onSearch = { [weak self] text, forward in self?.find(text, forward: forward) }
            find.onClose = { [weak self] in self?.closeFind(focusPage: true) }
            return find
        }, placed: { [weak card = root.card] find in
            guard let card else { return }
            find.translatesAutoresizingMaskIntoConstraints = false
            NSLayoutConstraint.activate([
                find.topAnchor.constraint(equalTo: card.topAnchor, constant: 10),
                find.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -10),
                find.widthAnchor.constraint(equalToConstant: 340),
                find.heightAnchor.constraint(equalToConstant: 38),
            ])
        })
        root.addSubview(find.slot)
        findLater = find
        let prompt = PermissionPrompt()
        prompt.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(prompt)
        let promptTop = prompt.topAnchor.constraint(equalTo: root.card.topAnchor, constant: PromptPlacement.margin)
        let promptLeading = prompt.leadingAnchor.constraint(equalTo: root.card.leadingAnchor, constant: PromptPlacement.margin)
        let promptRight = prompt.trailingAnchor.constraint(lessThanOrEqualTo: root.card.trailingAnchor, constant: -PromptPlacement.margin)
        let promptBottom = prompt.bottomAnchor.constraint(lessThanOrEqualTo: root.card.bottomAnchor, constant: -PromptPlacement.margin)
        // A window made smaller pulls a prompt beside a click back inside the card, and none of the four may size the card.
        for edge in [promptRight, promptBottom] { edge.priority = NSLayoutConstraint.Priority(745) }
        for place in [promptTop, promptLeading] { place.priority = NSLayoutConstraint.Priority(740) }
        NSLayoutConstraint.activate([promptTop, promptLeading, promptRight, promptBottom, prompt.widthAnchor.constraint(equalToConstant: 300)])
        prompt.onPlace = { [weak self, weak prompt, weak card = root.card] asking in
            guard let self, let prompt, let card else { return }
            var click: CGPoint?
            if let asking, let last = self.pageClick, last.page === asking, ProcessInfo.processInfo.systemUptime - last.at <= 5 {
                let point = card.convert(last.point, from: nil)
                click = CGPoint(x: point.x, y: card.isFlipped ? point.y : card.bounds.height - point.y)
            }
            prompt.layoutSubtreeIfNeeded()
            let origin = PromptPlacement.origin(card: card.bounds.size, prompt: prompt.fittingSize, click: click)
            promptLeading.constant = origin.x
            promptTop.constant = origin.y
        }
        prompt.onClaudeAnswer = { [weak self] allowed in self?.answerAsk(allowed) }
        permissionPrompt = prompt
        let note = Toast()
        note.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(note)
        let noteTop = note.topAnchor.constraint(equalTo: root.card.topAnchor, constant: ToastPlacement.margin)
        NSLayoutConstraint.activate([
            note.centerXAnchor.constraint(equalTo: root.card.centerXAnchor),
            note.widthAnchor.constraint(lessThanOrEqualTo: root.card.widthAnchor, constant: -32),
            noteTop,
            note.heightAnchor.constraint(equalToConstant: 32),
        ])
        note.top = noteTop
        note.drop = { [weak self, weak card = root.card] size in
            guard let self, let card else { return ToastPlacement.margin }
            return Toast.top(size, in: card, under: [permissionPrompt, findBar, stage?.hangPrompt.made, cardDialog?.view.shownPanel])
        }
        prompt.onShown = { [weak note] in note?.settle() }
        dialogs.view.onShown = { [weak note] in note?.settle() }
        toast = note
        let empty = Later<EmptyCard>({ [weak self] in
            let empty = EmptyCard()
            empty.onNewTab = { [weak self] in self?.newTab(nil) }
            empty.onTile = { [weak self] id in self?.pick(id) }
            empty.onRecent = { [weak self] page in page.kind == .closed ? self?.reopen(page.id) : self?.unarchive(page.id) }
            empty.pageIcon = { [weak self] url, done in self?.pageIcon(url, done) }
            return empty
        }, placed: { [weak card = root.card] empty in
            guard let card else { return }
            empty.translatesAutoresizingMaskIntoConstraints = false
            // The lists change under the field, so the field keeps a fixed height on the card and gives way only in a short window.
            let above = NSLayoutGuide()
            card.addLayoutGuide(above)
            let resting = empty.topAnchor.constraint(equalTo: above.bottomAnchor)
            // The clamps stay active while the card hides, so they sit under the window's own size or they would hold a short window tall.
            resting.priority = NSLayoutConstraint.Priority(480)
            let clear = empty.bottomAnchor.constraint(lessThanOrEqualTo: card.bottomAnchor, constant: -24)
            clear.priority = NSLayoutConstraint.Priority(490)
            NSLayoutConstraint.activate([
                above.topAnchor.constraint(equalTo: card.topAnchor),
                above.heightAnchor.constraint(equalTo: card.heightAnchor, multiplier: 0.28),
                resting,
                clear,
                empty.topAnchor.constraint(greaterThanOrEqualTo: card.topAnchor, constant: 24),
                empty.centerXAnchor.constraint(equalTo: card.centerXAnchor),
            ])
        })
        root.addSubview(empty.slot)
        emptyLater = empty
        let list = TabSwitcherView()
        list.attach(to: root, over: root.card)
        list.onPick = { [weak self] id in self?.endSwitch(commit: true, choice: id) }
        switcherView = list
        let drop = SplitDropView()
        root.addSubview(drop)
        splitDropView = drop
        return note
    }

    private func makeStage(root: ShellView, win: HushWindow, note: Toast) {
        stage = PageStage(card: root.card, window: win)
        stage?.onClaudeEnded = { [weak self] in
            MainActor.assumeIsolated { self?.claudePageEnded() }
        }
        stage?.onFocusBack = { [weak self] in self?.focusPage() }
        stage?.claudeBar.onBack = { [weak self] in self?.leaveClaudePage() }
        stage?.claudeBar.onPause = { [weak self] in self?.claudePause() }
        stage?.claudeBar.onDone = { [weak self] in self?.claudeAnswer(yes: true) }
        stage?.claudeBar.onCancel = { [weak self] in self?.claudeAnswer(yes: false) }
        stage?.claudeBar.onReject = { [weak self] in self?.claudeAnswer(yes: false) }
        stage?.claudeBar.onPick = { [weak self] index in self?.claudePick(index) }
        stage?.claudeBar.onPickerOpen = { [weak self] in self?.refreshClaudePage() }
        let full = FullScreenMode(shell: root, window: win, toast: note, testing: testing)
        full.isShown = { [weak self] in self?.page === $0 }
        full.onEnter = { [weak self] in self?.extensionPopups?.close("full screen") }
        full.onSolo = { [weak self] page in self?.stage?.solo = page }
        fullScreen = full
    }

    private func wireWindowEvents(win: HushWindow, root: ShellView, bar: CommandBar) {
        let popups = ExtensionPopups(root: root, window: win)
        popups.below = bar
        popups.focusPage = { [weak self] in self?.focusPage() }
        extensionPopups = popups
        win.onKeyEquivalent = { [weak self] event in
            guard let self else { return false }
            if quitKey(event, toast: toast) { return true }
            // The ask covers the command bar, so the bar's keys wait until the ask is answered.
            if let appAsk, appAsk.showing != nil { return appAsk.keyEquivalent(event) }
            return commandBar?.keyEquivalent(event) == true
        }
        win.onScroll = { [weak self] event in self?.shell?.sidebar.claimTracked(event) == true }
        win.onMouseDown = { [weak self, weak popups] event in
            if let self, historyShown, !historyTakes(event) { closeHistory(focus: false) }
            self?.shell?.sidebar.clickEndsRename(event)
            if let sidebar = self?.shell?.sidebar, sidebar.downloadsShown, !sidebar.downloadsTake(event.locationInWindow) {
                sidebar.showDownloads(false)
            }
            popups?.mouseDown(event)
            self?.paneClicked(event)
            self?.pageTouched(event)
        }
        win.onKeyDown = { [weak self] event in self?.pageTouched(event) }
        win.inTitleRow = { [weak self, weak win] point in
            guard let shell = self?.shell, let win, let content = win.contentView,
                  !shell.toolbar.isHidden, !win.styleMask.contains(.fullScreen),
                  point.y >= content.bounds.height - ToolbarView.height,
                  let hit = content.hitTest(point) else { return false }
            return hit.mouseDownCanMoveWindow && !hit.isDescendant(of: shell.card) && !hit.isDescendant(of: shell.toolbar.pill)
        }
        // Ctrl is still down while the switcher shows, so its Escape comes with flags.
        win.onEscape = { [weak self, weak popups] flags in
            if flags.isEmpty, self?.appAsk?.escape() == true { return true }
            if self?.switcher != nil {
                self?.endSwitch(commit: false)
                return true
            }
            if flags.isEmpty, self?.historyShown == true {
                self?.closeHistory()
                return true
            }
            if flags.isEmpty, self?.shell?.sidebar.downloadsShown == true {
                self?.shell?.sidebar.showDownloads(false)
                return true
            }
            if flags.isEmpty, self?.panelFocused == true {
                self?.leavePanel()
                return true
            }
            return flags.isEmpty && popups?.escape() == true
        }
        (NSApp as? HushApplication)?.onAction = { [weak self] action in
            self?.usage.record(action)
            Tracer.note(.command(NSStringFromSelector(action)))
        }
        Tracer.watchSystem()
        (NSApp as? HushApplication)?.onFlagsChanged = { [weak self] event in
            if !event.modifierFlags.contains(.control) { self?.endSwitch(commit: true) }
        }
        // Hush's menu had the key before the page, so the shown Space's extensions hear it last.
        (NSApp as? HushApplication)?.onKeyBack = { [weak self] event in
            guard let self, let page, let browser = shownBrowser else { return false }
            return browser.runExtensionKey(event, passedOnBy: page)
        }
        NotificationCenter.default.addObserver(forName: NSApplication.didResignActiveNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.endSwitch(commit: false) }
        }
    }

    private func wireExtensionBar(_ toolbar: ToolbarView) {
        let extensions = toolbar.extensionBar
        extensions.onRun = { [weak self] id, anchor in
            guard let self, let browser = self.shownBrowser else { return }
            self.extensionPopups?.run(id, from: anchor, in: browser)
        }
        extensions.onUnpin = { [weak self] id in self?.shownBrowser?.unpin(id) }
        extensions.onManage = { [weak self] id in self?.openInNewTab(id.map { "\(HushEngine.extensionsPage)/?id=\($0)" } ?? HushEngine.extensionsPage) }
        extensions.isShared = { [weak self] id in self?.shareable(id)?.shared }
        extensions.onShare = { [weak self] id in self?.toggleShare(id) }
    }

    private func showAtLaunch(_ win: HushWindow, focus sidebar: SidebarView) {
        // AppKit hands a new window's focus to its first text field and builds the field editor for it, so the sidebar holds focus until a page or a field takes it.
        win.makeFirstResponder(sidebar)
        if testing {
            win.placeOffscreen = true
            win.setFrameOrigin(NSPoint(x: -20000, y: 0))
            win.orderFrontRegardless()
            actAsKey(win)
        } else if options.afterUpdate == .hidden {
            Log.line("opened hidden after an update")
            if !NSApp.isHidden { NSApp.hide(nil) }
            win.orderFront(nil)
        } else if options.afterUpdate == .background {
            Log.line("opened behind the front app after an update")
            win.orderFront(nil)
        } else {
            win.makeKeyAndOrderFront(nil)
            NSApp.activate()
        }
        updater = Updater(dir: supportDir.appending(path: "update"), bundle: Bundle.main.bundleURL, testing: testing, hooks: .init(
            busy: { [weak self] in self?.updateBusy() ?? [] },
            typedAgo: { [weak self] in self?.typedAgo() },
            quit: { NSApp.terminate(nil) },
            toast: { [weak self] text in self?.toast?.show(text, .done) },
            changed: { [weak self] in self?.showUpdateItem() }))
        updater.start()
    }

    // MARK: Updates

    // What a restart would end or lose. An agent's task and a lent tab die with the control socket.
    private func updateBusy() -> [String] {
        var reasons: [String] = []
        if !agents.live.isEmpty { reasons.append("an agent task is open") }
        if !agents.lends.all.isEmpty { reasons.append("a tab is lent to an agent") }
        if runs.all.contains(where: \.busy) { reasons.append("Ask Claude is answering") }
        if downloads.rows.contains(where: { $0.state == .running }) { reasons.append("a download is running") }
        if engine.pages.contains(where: \.isAudible) { reasons.append("a page is playing sound") }
        if engine.pages.contains(where: { $0.mediaPlaying == true }) { reasons.append("a page is playing media") }
        if pipMade?.isShown == true { reasons.append("Picture in Picture is open") }
        if capture != nil { reasons.append("a page capture is open") }
        if fullScreen?.page != nil { reasons.append("a page is in full screen") }
        if !popups.isEmpty { reasons.append("a pop-up window is open") }
        if littles.contains(where: \.isPrivate) { reasons.append("a private window is open") }
        if linkPeek != nil { reasons.append("a Peek is open") }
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

    @objc func showMainWindow(_ sender: Any?) {
        guard let win = window as? HushWindow else { return }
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

    // The tab in the card and the Space that holds it.
    var front: (tabs: SpaceTabs, id: String)? {
        if let guest { return guest }
        guard let current, let id = current.list.active else { return nil }
        return (current, id)
    }

    var shownBrowser: HushBrowser? { (guest?.tabs ?? current)?.browser }

    // Extensions and the engine's own asks go by the browser the engine calls focused, so that is the shown Space's while the main window is key.
    private func settleFront() {
        frontLater?.cancel()
        frontLater = nil
        guard let window else { return }
        let shown = shownBrowser
        for tabs in spaceTabs.values {
            tabs.browser.follow(window.frame)
            if tabs.browser !== shown { tabs.browser.isFront = false }
        }
        shown?.isFront = window.isKeyWindow
    }

    // The Space the engine calls focused, which follows the shown one a moment later.
    var engineFront: String? { spaceTabs.first { $0.value.browser.isFront }?.key }

    // The engine's work on a focus change holds the main thread 3 to 5 ms, so a newly shown Space takes the focus once its page has drawn.
    func settleFrontSoon() {
        frontLater?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.settleFront() }
        frontLater = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.1, execute: work)
    }

    // A Space the user hasn't opened this launch has its list in tabs.json only.
    func tabList(of space: String) -> TabList? { spaceTabs[space]?.list ?? tabsFile.spaces[space] }

    var listShown: TabList? { previewSpace.flatMap { tabList(of: $0.id) } ?? current?.list }

    // Every Space's favorites in the window's one order, each with the Space that holds it.
    var favoriteTiles: [(id: String, home: Space)] {
        var homes: [String: Space] = [:]
        let bySpace = spaces.list.map { space -> [String] in
            let ids = tabList(of: space.id)?.favorites.map(\.id) ?? []
            for id in ids where homes[id] == nil { homes[id] = space }
            return ids
        }
        return WindowFavorites.arranged(bySpace: bySpace, saved: tabsFile.favorites ?? []).compactMap { id in homes[id].map { (id, $0) } }
    }

    func favoriteHome(_ id: String) -> Space? {
        spaces.list.first { tabList(of: $0.id)?.isFavorite(id) == true }
    }

    func tabsChanged(_ tabs: SpaceTabs, _ change: SpaceTabs.Change) {
        let save = change != .redraw
        // Only a favorite shows outside its own Space, so one that stops being a favorite gives the card back.
        if let guest, guest.tabs === tabs, !tabs.list.isFavorite(guest.id) { showTab(current?.list.active) }
        if tabs === current {
            // A launch or an Arc import brings hundreds of icons at once, and a page rewrites its title often, so only the user's own moves redraw at once.
            if change == .save { refreshSidebar() } else { refreshSidebarSoon() }
            // Closing or pinning a tab's opener changes whether Back can leave it.
            updateNavButtons()
            if save { syncPanesSoon() }
        } else if shownReads(tabs.space.id, favorites: !tabs.list.favorites.isEmpty) {
            refreshSidebarSoon()
            if tabs === guest?.tabs { updateNavButtons() }
        }
        if save {
            scheduleSave()
            armArchive()
        }
    }

    // The shown sidebar reads another Space only through its favorite tiles, including one that is leaving, and through the swipe's preview.
    private func shownReads(_ space: String, favorites: Bool) -> Bool {
        favorites || shownTileHomes.contains(space) || previewSpace?.id == space
    }

    private func refreshSidebarSoon() {
        guard !sidebarRefreshQueued else { return }
        sidebarRefreshQueued = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.sidebarRefreshQueued = false
            self.refreshSidebar()
        }
    }


    func refreshSidebar() {
        guard let current, let sidebar = shell?.sidebar else { return }
        let forward = pagingForward
        pagingForward = nil
        let picture = forward == nil ? nil : sidebar.pictureList()
        // A favorite made later goes after the tiles already on screen, so the order shown is the one kept.
        let shown = favoriteTiles
        shownTileHomes = Set(shown.map(\.home.id))
        session.keepFavorites(shown.map(\.id))
        sidebarBuilder.refreshMedia()
        sidebar.update(sidebarBuilder.model(for: current.space), list: previewSpace.map(sidebarBuilder.model(for:)))
        if let forward { sidebar.enterList(forward: forward, leaving: picture) }
        if emptyCard?.isHidden == false { showEmptyNote() }
        // A chat redraws its whole transcript, so only the empty state follows a title change from here.
        // A chat's text stays as it is through a sidebar change, while its chips follow a closed or renamed tab.
        if answerCard?.run == nil { refreshPanel() } else if shell?.panelShown == true, panelKey == shownPanelKey {
            answerCard?.chipRow.show(chatChips())
        }
        sidebarBuilder.rowTitles.sweep()
    }

    func media(_ command: MediaCommand) {
        guard let shown = sidebarBuilder.shown, let page = spaceTabs[shown.space]?.pages[shown.tab] else { return }
        switch command {
        case .show: Task { await showTab(shown.tab, in: shown.space) }
        case .control(let control): page.controlMedia(control)
        }
    }

    func scheduleSave() { session.schedule() }

    func saveTabs() { session.save() }

    private func collectTabs() {
        for (id, tabs) in spaceTabs { tabsFile.spaces[id] = tabs.saved }
        let tiles = favoriteTiles
        session.keepFavorites(tiles.map(\.id))
        favoriteIcons.keep(Dictionary(tiles.compactMap { tile in spaceTabs[tile.home.id]?.icons[tile.id].map { (tile.id, $0) } }, uniquingKeysWith: { first, _ in first }),
                           favorites: Set(tiles.map(\.id)))
        if let current { tabsFile.active = current.space.id }
        // A full-screen frame is the whole display, so the frame from before full screen stays saved.
        if let window, !window.styleMask.contains(.fullScreen) { tabsFile.window = WindowFrame(window.frame) }
        // A quit closes every Little window before the engine names their closed windows, so the list stays as the quit's first save left it.
        if !quitting {
            let kept = savedLittles().map(\.little) + pendingLittles
            tabsFile.littles = kept.isEmpty ? nil : kept
        }
    }

    // The read-only address over Claude's page shows that page's URL, so Return there must not load it into the tab underneath.
    @objc private func addressEntered(_ sender: NSTextField) {
        guard sender.isEditable, let url = AddressInput.resolve(sender.stringValue), current != nil else { return }
        if page == nil {
            Task { await openURL(url) }
        } else {
            page?.load(url)
            focusPage()
        }
    }

    // MARK: Copy URL

    @objc func printPage(_ sender: Any?) {
        guard let page = little?.page ?? page, page.webDialog == nil else { return }
        page.printPage()
    }

    @objc func savePage(_ sender: Any?) {
        guard let page, page.webDialog == nil else { return }
        page.savePage()
    }

    @objc func copyURL(_ sender: Any?) {
        let little = little
        if little == nil, let picked = shell?.sidebar.list.selection, !picked.isEmpty { return copyLinks(tabs: picked) }
        guard let url = (little?.page ?? displayPage)?.url?.absoluteString else { return NSSound.beep() }
        copy(url: url, in: little)
    }

    func copyLink(tab id: String) {
        guard let url = current?.list.tab(id)?.url ?? favoriteHome(id).flatMap({ tabList(of: $0.id)?.tab(id)?.url }) else { return }
        copy(url: url)
    }

    func copyLinks(tabs ids: [String]) {
        let urls = ids.compactMap { current?.list.tab($0)?.url }.map(CleanLink.clean)
        guard !urls.isEmpty else { return }
        copy(urls.joined(separator: "\n"), toast: urls.count == 1 ? "Copied 1 link" : "Copied \(urls.count) links")
    }

    @objc func copyMarkdownURL(_ sender: Any?) {
        let little = little
        guard let page = little?.page ?? displayPage, let url = page.url?.absoluteString else { return NSSound.beep() }
        copy(MarkdownLink.text(title: page.title, url: CleanLink.clean(url)), toast: "Copied URL as Markdown", in: little)
    }

    func copy(url: String, in little: LittleWindow? = nil) {
        copy(CleanLink.clean(url), toast: "Copied URL", isURL: true, in: little)
    }

    // The main window may sit behind a Little window or on another screen, so a Little window's copy shows its own toast.
    private func copy(_ text: String, toast message: String, isURL: Bool = false, in little: LittleWindow? = nil) {
        let item = NSPasteboardItem()
        item.setString(text, forType: .string)
        if isURL { item.setString(text, forType: .URL) }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.writeObjects([item])
        (little?.toast ?? toast)?.show(message, .copied)
    }

    // MARK: Zoom

    @objc func zoomIn(_ sender: Any?) { zoom(by: ZoomSteps.next(after:)) }
    @objc func zoomOut(_ sender: Any?) { zoom(by: ZoomSteps.previous(before:)) }

    @objc func actualSize(_ sender: Any?) {
        page?.resetZoom()
        showZoom()
    }

    private func zoom(by step: (Double) -> Double?) {
        guard let page, let factor = step(page.zoom) else { return NSSound.beep() }
        page.setZoom(factor)
        showZoom()
    }

    private func showZoom() {
        shell?.toolbar.showZoom(page.flatMap { ZoomSteps.percent($0.zoom) })
    }

    // MARK: Opening URLs

    func openExternal(_ urls: [URL]) {
        guard ready else { return pendingURLs += urls }
        Task {
            var shows: NSWindow?
            for url in urls {
                let little = current.map { linkOpensLittle(url, from: $0.space.id) } ?? false
                shows = await (little ? openLittle(url)?.window : openURL(url)) ?? shows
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

    func openURL(_ url: URL) async -> NSWindow? {
        guard let from = current?.space.id else { return nil }
        let target = LinkRouter.space(for: url, in: spaces.list, current: from)
        if target != from, let space = spaces.find(target) { await activate(space, startTab: false) }
        guard let tabs = current, tabs.space.id == target else {
            Log.line("FAIL a link for \(target) was dropped because that Space didn't load")
            return nil
        }
        // A Space switch already pages the list in, so only a tab in the Space the user is in drops in.
        showTab(target == from ? dropIn(url, in: tabs) : tabs.openTab(url))
        return window
    }

    // Like Arc, the field shows the site until the user edits it, then the whole URL with all of it selected.
    private func restoreAddress() {
        let shown = displayPage?.address.map(AddressInput.display) ?? ""
        addressField?.stringValue = shown
        syncedAddress = shown
        shell?.toolbar.showTitle(displayPage.flatMap { shown in shown.address.flatMap { AddressInput.title(shown.title, for: $0) } })
    }

    // Claude's page keeps the field read only, so a click there selects the whole URL for a copy and typing changes nothing.
    private func editAddress() {
        guard let field = addressField, let url = displayPage?.address, field.stringValue == syncedAddress else { return }
        field.stringValue = AddressInput.full(url)
        syncedAddress = field.stringValue
        DispatchQueue.main.async { field.currentEditor()?.selectAll(nil) }
    }

    func focusPage() {
        if appAsk?.focus() == true || cardDialog?.focus() == true { return }
        // The engine can answer a close after the user opened the command bar, so the tab it shows next leaves the bar its keys.
        if commandBar?.isHidden == false { return }
        guard let host = stage?.focusHost, let target = window?.focusPage(in: host) else { return }
        Log.line("page focus: \(page?.hasFocus ?? false), responder \(type(of: target))")
    }

    func pageChanged(_ changed: HushPage) {
        for wait in loadWaits where wait.page === changed && changed.commits > wait.past && !changed.isLoading {
            settle(wait, true)
        }
        if changed === claudeShownPage {
            refreshClaudePage()
            refreshClaudeChrome()
        }
        // Playwright treats a crashed page as gone for good, so the lend ends and the user lends the tab again after a reload.
        if changed.crash != nil, let lend = agents.lends.lend(for: changed) { agents.lends.unlend(lend.name, reason: .crashed) }
        stage?.refresh(changed)
        toast?.settle()
        // Zap and Capture belong to one site on a page that answers, so a move to another site, a crash or a hang ends them.
        if let zap, changed === zap.page,
           changed.crash != nil || changed.isHung || changed.url?.host().flatMap(ZapList.site) != zap.site { endZap() }
        if let capture, changed === capture.page,
           changed.crash != nil || changed.isHung || changed.url?.host().flatMap(ZapList.site) != capture.site { endCapture() }
        if let boosting, changed === boostPage, changed.url?.host().flatMap(ZapList.site) != boosting { endBoost() }
        // Every page in every Space lands here, so the sidebar redraws only when the media bar would change.
        if sidebarBuilder.mediaRow() != sidebarBuilder.shown { refreshSidebar() }
        guard changed === page else { return }
        showZoom()
        shell?.toolbar.showInsecure(changed.security == .insecure)
        showStoreOffer()
        showDevBar()
        // Focus alone doesn't block the update, only text the user typed and hasn't sent yet.
        if let field = addressField, let url = changed.address,
           field.currentEditor() == nil || field.stringValue == syncedAddress {
            let shown = field.currentEditor() == nil ? AddressInput.display(url) : AddressInput.full(url)
            field.stringValue = shown
            syncedAddress = shown
        }
        shell?.toolbar.showTitle(changed.address.flatMap { AddressInput.title(changed.title, for: $0) })
        window?.title = windowTitle(changed.title)
        updateNavButtons()
        // A cross-process navigation swaps the engine's view and AppKit drops focus to the window, so put it back.
        if let win = window, win.firstResponder === win { focusPage() }
    }

    func refreshExtensions() {
        let actions = shownBrowser?.actions ?? []
        shell?.toolbar.showExtensions(actions)
        showStoreOffer()
        if let shown = extensionPopups?.shown, !actions.contains(where: { $0.id == shown.popup.id }) {
            extensionPopups?.close("extension removed")
        }
    }

    @objc func manageExtensions(_ sender: Any?) { openInNewTab(HushEngine.extensionsPage) }
    @objc func showHistory(_ sender: Any?) { openInNewTab(HushEngine.historyPage) }
    @objc func deleteBrowsingData(_ sender: Any?) {
        guard let space = current?.space else { return NSSound.beep() }
        let form = DeleteDataForm(spaces: [space.name] + spaces.sharing(space.id).map(\.name))
        var ask = Ask(title: "Delete Browsing Data", message: "Site permissions and extensions stay. This can't be undone.",
                      confirm: "Delete Data", destructive: true, form: form)
        ask.ready = { [weak form] in form?.pick.isEmpty == false }
        form.onChange = { [weak self] in self?.appAsk?.refresh() }
        showAsk(ask) { [weak self] text in
            guard text != nil else { return }
            Task { await self?.deleteData(form.pick, in: space) }
        }
    }

    private func deleteData(_ pick: DataDelete, in space: Space) async {
        guard let said = pick.toast else { return }
        guard let profile = try? await spaces.profile(for: space) else {
            toast?.show("Couldn't open \(space.name)'s profile", .problem)
            return
        }
        await profile.deleteData(pick)
        toast?.show(said, .removed)
    }

    func openInNewTab(_ address: String) {
        guard let current, let url = URL(string: address) else { return }
        showTab(dropIn(url, in: current))
    }

    // A new tab drops into the list the way a background link's row does, while its page shows at once.
    private func dropIn(_ url: URL, in tabs: SpaceTabs) -> String {
        guard tabs === current, let shell, shell.sidebarShown || shell.sidebarPeeking else { return tabs.openTab(url) }
        var id = ""
        shell.sidebar.list.gliding(.open) { id = tabs.openTab(url) }
        return id
    }

    // The toolbar reads Claude's page while the card shows it: its address, its Back and Forward, its load, and no
    // developer bar. Leaving puts the tab's own address and buttons back.
    func refreshClaudeChrome() {
        guard let shown = claudeShownPage else {
            addressField?.isEditable = true
            if addressField?.currentEditor() == nil { restoreAddress() }
            shell?.toolbar.showInsecure(page?.security == .insecure)
            showZoom()
            showStoreOffer()
            window?.title = windowTitle(page?.title)
            updateNavButtons()
            showDevBar()
            return
        }
        addressField?.isEditable = false
        let selected = addressField?.currentEditor() != nil
        let drawn = shown.address.map(selected ? AddressInput.full : AddressInput.display) ?? ""
        if !selected || addressField?.stringValue != drawn {
            addressField?.stringValue = drawn
            syncedAddress = drawn
        }
        shell?.toolbar.showTitle(shown.address.flatMap { AddressInput.title(shown.title, for: $0) })
        shell?.toolbar.showInsecure(shown.security == .insecure)
        window?.title = windowTitle(shown.title)
        updateNavButtons()
        showDevBar()
    }

    func updateNavButtons() {
        guard let toolbar = shell?.toolbar else { return }
        let shown = displayPage
        toolbar.back.isEnabled = claudeShownPage.map(\.canGoBack) ?? canGoBack
        toolbar.forward.isEnabled = shown?.canGoForward ?? false
        toolbar.reload.isEnabled = shown != nil
        toolbar.showStop(shown?.isLoading == true)
        toolbar.loadGlow.show(loading: shown?.isLoading == true, progress: shown?.loadProgress ?? 0, page: shown.map(ObjectIdentifier.init))
    }

    // MARK: Menu actions

    @objc func openLocation(_ sender: Any?) {
        if let little { return little.focusField() }
        endPeek()
        extensionPopups?.close("address")
        fullScreen?.end()
        guard let field = addressField else { return }
        window?.makeFirstResponder(field)
    }

    @objc func newTab(_ sender: Any?) {
        if let bar = commandBar, !bar.isHidden { return closeCommandBar(keep: true) }
        leaveLittle()
        endPeek()
        extensionPopups?.close("new tab")
        openCommandBar()
        guard let kept = keptBar, commandBar?.isHidden == false else { return }
        keptBar = nil
        commandBar?.restore(kept)
    }

    func newTab(inFolder id: String) {
        guard let folder = current?.list.folder(id) else { return }
        openBar(for: .folder(id), placeholder: "New Tab in \(folder.name)")
    }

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
        guard let window, !window.isVisible else { return true }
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
        fill(menu, "Recently Closed", current?.recentlyClosed(Self.recentlyClosedRows) ?? []) { [weak self] in self?.reopen($0) }
        fill(menu, "Archived Tabs", current?.archived(Self.archivedRows) ?? []) { [weak self] in self?.unarchive($0) }
    }

    // AppKit asks again on every Cmd key while the command bar holds the items it listed, so the items change only with the list.
    private func fill(_ menu: NSMenu, _ title: String, _ tabs: [Tab], pick: @escaping (String) -> Void) {
        guard let holder = menu.item(withTitle: title), let list = holder.submenu else { return }
        holder.isHidden = tabs.isEmpty
        guard tabs.map(\.id) != list.items.compactMap({ $0.representedObject as? String }) else { return }
        list.removeAllItems()
        for tab in tabs {
            let row = ClosureItem(HistoryLabel.text(title: tab.label, url: tab.url)) { pick(tab.id) }
            row.representedObject = tab.id
            if let icon = current?.icons[tab.id]?.copy() as? NSImage {
                icon.size = NSSize(width: 16, height: 16)
                row.image = icon
            }
            list.addItem(row)
        }
    }
}

extension AppController: NSTextFieldDelegate {
    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        guard selector == #selector(NSResponder.cancelOperation(_:)) else { return false }
        restoreAddress()
        if page != nil { focusPage() }
        return true
    }

    // Return ends editing before the field sends its action, so the site comes back a turn later, once the typed URL is read.
    func controlTextDidEndEditing(_ notification: Notification) {
        guard let field = addressField, notification.object as AnyObject? === field else { return }
        DispatchQueue.main.async { [weak self] in
            if field.currentEditor() == nil { self?.restoreAddress() }
        }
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
                _ = try await tabs(for: first, startTab: !fromLink) { [self] in
                    await turn()
                    openWindow()
                    await turn()
                }
                await activate(first, startTab: !fromLink)
                ready = true
                armArchive()
                armRepeats()
                startControl()
                let waiting = pendingURLs
                pendingURLs = []
                // A link that started Hush shows in front, so the Little windows that come back don't take focus from it.
                Task { await reopenLittles(focus: waiting.isEmpty && options.afterUpdate == nil) }
                if !waiting.isEmpty { openExternal(waiting) }
            } catch {
                Log.line("FAIL the \(first.name) profile failed to load: \(error)")
                shutdown()
            }
        }
    }

    // A page in the shown Space opens nearly every popup, so a popup on the shown Space's profile belongs to it.
    func engine(_ engine: HushEngine, didOpenPopup browser: HushBrowser) {
        let popup = PopupWindow(browser: browser, offscreen: testing)
        let shown = (guest?.tabs ?? current).flatMap { $0.browser.profile === browser.profile ? $0.space.id : nil }
        popup.space = shown ?? spaceTabs.values.first { $0.browser.profile === browser.profile }?.space.id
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
    func pipShown(_ page: HushPage) { pipWindow.show(page, near: window?.screen) }
    func pipChanged(_ page: HushPage) { pipMade?.refresh(page) }
    func pipEnded(_ page: HushPage) { pipMade?.hide(page) }

    // Back to Tab shows the video's tab in its own Space, and the video plays on in the page.
    func pipBack(_ page: HushPage) {
        guard let (spaceID, id) = spaceTabs.lazy.compactMap({ entry in entry.value.id(of: page).map { (entry.key, $0) } }).first else {
            return page.endPiP(stopPlayback: false)
        }
        Task {
            await showTab(id, in: spaceID)
            page.endPiP(stopPlayback: false)
            comeForward()
        }
    }
}

extension AppController: PageBackPresenter {
    func canLeaveBack(_ page: HushPage) -> Bool { page === self.page && openerOfShownTab != nil }

    func leaveBack(_ page: HushPage) {
        if page === self.page { returnToOpener() }
    }
}

extension AppController: ArcImportHost {}

extension AppController: SidebarSource {
    func favoriteIcon(_ id: String) -> NSImage? { favoriteIcons.icon(id) }
}
