import AppKit
import HushCore

enum WindowKind {
    case main, `private`
}

// One browser window's state: its shell, shown Space and overlays. AppController keeps what the app shares.
@MainActor
final class BrowserWindow: NSObject, SidebarSource {
    unowned let app: AppController
    let kind: WindowKind
    // Names a private window's browsers, so two private windows on one Space never share an id.
    let number: Int

    init(app: AppController, kind: WindowKind, number: Int = 0) {
        self.app = app
        self.kind = kind
        self.number = number
        super.init()
        if kind == .private { privateWidth = app.tabsFile.sidebarWidth }
    }

    var isPrivate: Bool { kind == .private }
    var isOpen: Bool { app.windows.contains(self) }
    static let privateTint = NSColor(calibratedRed: 0.36, green: 0.34, blue: 0.44, alpha: 1)

    var engine: HushEngine { app.engine }
    var spaces: Spaces! { app.spaces }
    var agents: AgentHost! { app.agents }
    var runs: ClaudeRuns! { app.runs }
    var sites: SiteLog { app.sites }
    var options: AppController.Options { app.options }
    var testing: Bool { app.testing }
    private var privateWidth: Double?
    // A private window's width stays in memory, so resizing it never reaches tabs.json.
    var sidebarWidth: Double? {
        get { isPrivate ? privateWidth : app.tabsFile.sidebarWidth }
        set { if isPrivate { privateWidth = newValue } else { app.tabsFile.sidebarWidth = newValue } }
    }
    var favoriteOrder: [String] { app.tabsFile.favorites ?? [] }

    func savedList(of space: String) -> TabList? { isPrivate ? app.sharedList(of: space) : app.tabsFile.spaces[space] }

    func logged(_ name: @autoclosure () -> String) -> String { isPrivate ? "a private page" : name() }
    func scheduleSave() { if !isPrivate { app.scheduleSave() } }
    func armArchive() { if !isPrivate { app.armArchive() } }

    func tint(of space: Space, at index: Int) -> NSColor {
        isPrivate ? Self.privateTint : SpaceColor.color(for: space, at: index)
    }

    var window: NSWindow?
    var addressField: NSTextField?
    var shell: ShellView?
    var lights: WindowLights?
    var stage: PageStage?
    var findWasShown = false
    var claudeChromeHidden = false
    var cardDialog: CardDialog?
    var claudeDialog: CardDialog?
    var openDialog: CardDialog? { claudeDialog?.showing != nil ? claudeDialog : cardDialog }
    var appAsk: AppAsk?
    var recordingLater: Later<RecordingView>?
    var page: HushPage? {
        didSet { if page !== oldValue { showDevBar(); screenChanged() } }
    }
    // Every page the card shows, which is several for a split, with the focused one as page.
    var shownPanes: [HushPage] = []
    var panesPending = false
    var syncedAddress: String?
    var spaceTabs: [String: SpaceTabs] = [:]
    // A Space's open waits on its profile and then on its restore, so a second caller waits for the first one's Space.
    var opening: [String: Task<SpaceTabs, Error>] = [:]
    var current: SpaceTabs? { didSet { settleFrontSoon() } }
    // A favorite of another Space showing in the card, while the Space in front keeps its own shown tab behind it.
    var guest: (tabs: SpaceTabs, id: String)? { didSet { settleFrontSoon() } }
    var wantedGuest: String?
    // The Space the user asked for last, so a slow first load can't take the window back from a later switch.
    var wanted: String?
    var sidebarRefreshQueued = false
    var swipe: Swipe?
    // The list shows this Space's rows while a swipe looks at it, so a refresh in between keeps them.
    var previewSpace: Space?
    // A committed swipe waits for its Space's profile, so fingers in that time do nothing.
    var committing: String?
    lazy var sidebarBuilder = SidebarModelBuilder(host: self)
    var commandBar: CommandBar?
    var barJob = BarJob.tab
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
    // What the bar held when Cmd+T closed it, so the next Cmd+T brings it back.
    var keptBar: CommandBar.Kept?
    var barCommands: [MenuCommands.Entry] = []
    // The page URL of each closed or archived tab command, so removing its row can forget the page.
    var barPages: [String: String] = [:]
    // Recently Closed commands newest first, since the menu lists them in its own order.
    var barClosed: [Command] = []
    var barSites: [SearchSite] = []
    var cardLater: Later<AnswerCard>?
    // A chat opened from Agents that wasn't asked on the shown tab, so the panel shows it until the page changes.
    var looseChat: String?
    // The title's history floats under the header until the user opens a chat, clicks outside it or leaves the tab.
    var historyShown = false
    // Each tab keeps its panel the way the user left it. A split counts as its first tab, and "" stands for no tab.
    var panelKey: String?
    var sidebarHide: Timer?
    var shownTileHomes: Set<String> = []
    var toast: Toast?
    var emptyLater: Later<EmptyCard>?
    var extensionNoteLater: Later<ExtensionNote>?
    var extensionListLater: Later<ExtensionList>?
    var pendingNote: (id: String, name: String, at: TimeInterval)?
    // The bar lists the closed tabs and opens a typed address itself, so the empty note waits under it until it closes.
    var noteUnderBar = false
    var switcherView: TabSwitcherView?
    var splitDropView: SplitDropView?
    var findLater: Later<FindBar>?
    var findTop: NSLayoutConstraint?
    weak var findPage: HushPage?
    // Each search bumps this, so answers to an older search can't overwrite the count.
    var findAsk = 0
    var boosting: String?
    weak var boostPage: HushPage?
    var zap: ZapSession?
    var capture: CaptureSession?
    var peekLater: Later<LinkPeekView>?
    // The Peek dims the page under it, so the page's link status pill stays away while the Peek shows.
    var linkPeek: LinkPeek? { didSet { stage?.statusHeld = linkPeek != nil } }
    var switcher: TabSwitcher?
    var switches = 0
    // The pages asked for a thumbnail by the open switch, which lets go of each when it ends.
    var switchAsked: [HushPage] = []
    // The user moves between Spaces mid-task, so Ctrl+Tab reads one list for the window instead of each Space's own.
    var recentTabs = RecentTabs()
    var permissionPrompt: PermissionPrompt?
    var pageClick: (page: HushPage, point: NSPoint, at: TimeInterval)?
    var fullScreen: FullScreenMode?
    var extensionPopups: ExtensionPopups?
    // The task whose page shows in the card, so the sidebar row, the strip and Cmd+W read one name.
    var claudeTask: String?
    var frontLater: DispatchWorkItem?
    // The old list's picture is a main-thread draw, so the refresh that swaps the list takes it and the page is asked to show first.
    var pagingForward: Bool?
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

    func favoriteIcon(_ id: String) -> NSImage? { app.favoriteIcons.icon(id) }
    var downloads: DownloadList { isPrivate ? app.privateDownloads : app.downloads }

    func build() {
        let win = makeWindow()
        let field = makeAddressField()
        let toolbar = ToolbarView(addressField: field)
        toolbar.onHistoryMenu = { [weak self] forward in self?.historyMenu(forward: forward) }
        let sidebar = SidebarView()
        sidebar.actions = self
        if isPrivate {
            sidebar.showPrivateLabel()
            sidebar.list.offersClaude = false
            toolbar.ask.isHidden = true
        }
        let root = ShellView(sidebar: sidebar, toolbar: toolbar)
        root.onPointer = { [weak self] point in self?.sidebarPointer(point) }
        root.onDockMoved = { [weak self] in
            guard let bar = self?.commandBar, !bar.isHidden else { return }
            bar.needsLayout = true
        }
        root.onSidebarResized = { [weak self] width in self?.sidebarResized(width) }
        if let width = sidebarWidth { root.resizeSidebar(CGFloat(width)) }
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
                MainActor.assumeIsolated {
                    if name == NSWindow.didBecomeKeyNotification, let self { self.app.lastKeyed = self; if self.isPrivate { self.app.lastPrivate = self } }
                    self?.settleFront()
                    // A sheet takes the key a turn after its window gives it up.
                    if name == NSWindow.didResignKeyNotification { DispatchQueue.main.async { self?.app.agents?.userMoved() } }
                }
            }
        }
        // Chats come back from the last launch, so the button knows which of them needs the user before any of them changes.
        refreshAskButton()
        wireWindowEvents(win: win, root: root, bar: bar)
        wireExtensionBar(toolbar)
        showAtLaunch(win, focus: sidebar)
    }

    func makeWindow() -> HushWindow {
        let win = HushWindow(
            contentRect: AppController.firstFrame,
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        win.title = isPrivate ? "Private" : "Hush"
        if isPrivate { win.delegate = self }
        win.titleVisibility = .hidden
        win.titlebarAppearsTransparent = true
        win.minSize = NSSize(width: 640, height: 420)
        win.isReleasedWhenClosed = false
        lights = WindowLights(window: win, row: ToolbarView.height / 2)
        win.center()
        if isPrivate {
            win.appearance = NSAppearance(named: .darkAqua)
            win.setFrame(app.nextPrivateFrame(size: win.frame.size, minimum: win.minSize), display: false)
            win.onFrameSettled = { [weak app] in app?.rememberPrivateFrame($0) }
        } else if let saved = app.tabsFile.window,
           let frame = WindowPlacement.frame(saved: saved.rect, screens: NSScreen.screens.map(\.visibleFrame), minimum: win.minSize) {
            win.setFrame(frame, display: false)
        }
        return win
    }

    func makeAddressField() -> AddressField {
        let field = AddressField(string: "")
        field.onFocus = { [weak self] in self?.editAddress() }
        syncedAddress = field.stringValue
        field.placeholderString = "Search or enter address"
        field.target = self
        field.action = #selector(BrowserWindow.addressEntered(_:))
        field.delegate = self
        // A text field also fires its action when editing ends, so clicking into the page would reload it.
        field.cell?.sendsActionOnEndEditing = false
        addressField = field
        return field
    }

    func makeCommandBar(root: ShellView) -> CommandBar {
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

    func makeAnswerCard(root: ShellView) -> Later<AnswerCard> {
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
                if let name = card?.run { return app.runs.pick(model: model, for: name) }
                app.runs.pickForNewChats(model: model)
                refreshPanel()
            }
            card.onPickEffort = { [weak self, weak card] effort in
                guard let self else { return }
                if let name = card?.run { return app.runs.pick(effort: effort, for: name) }
                app.runs.pickForNewChats(effort: effort)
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
                self?.app.runs.stop(name)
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
                guard let self, let name = card?.run, let task = app.runs.tasks(of: name).first(where: { $0.ask != nil }) else { return }
                app.agents.answer(task, yes: true)
            }
            card.onNeedsCancel = { [weak self, weak card] in
                guard let self, let name = card?.run, let task = app.runs.tasks(of: name).first(where: { $0.ask != nil }) else { return }
                app.agents.answer(task, yes: false)
            }
            card.onOriginNote = { [weak self, weak card] in
                guard let self, let name = card?.run, let note = card?.originNote.shown else { return }
                switch note {
                case .closed: reopenOrigin(name)
                case .elsewhere: showChatTab(name)
                }
            }
            card.onNeedsShowPage = { [weak self, weak card] in
                guard let self, let name = card?.run, let task = app.runs.tasks(of: name).first(where: { $0.ask != nil }) else { return }
                showClaudePage(task: task.record.name)
            }
            card.panel.spaceTint = self?.shell?.tint
            return card
        }, placed: { [weak root] card in root?.dock(card) })
    }

    static func box(_ rect: CGRect, of view: NSView, in card: NSView) -> CGRect {
        let top = { (y: CGFloat) in view.isFlipped ? y : view.bounds.height - y }
        let down = { (point: NSPoint) in NSPoint(x: point.x, y: card.isFlipped ? point.y : card.bounds.height - point.y) }
        let from = down(card.convert(NSPoint(x: rect.minX, y: top(rect.minY)), from: view))
        let to = down(card.convert(NSPoint(x: rect.maxX, y: top(rect.maxY)), from: view))
        return CGRect(x: from.x, y: from.y, width: to.x - from.x, height: to.y - from.y)
    }

    func makeOverlays(root: ShellView, win: HushWindow) -> Toast {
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
        }, placed: { [weak self, weak card = root.card] find in
            guard let card else { return }
            find.translatesAutoresizingMaskIntoConstraints = false
            let top = find.topAnchor.constraint(equalTo: card.topAnchor, constant: 10)
            self?.findTop = top
            NSLayoutConstraint.activate([
                top,
                find.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -10),
                find.widthAnchor.constraint(equalToConstant: 340),
                find.heightAnchor.constraint(equalToConstant: 38),
            ])
            self?.clearFindOfStrips()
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
        prompt.onPlace = { [weak self, weak prompt, weak card = root.card] asking, under in
            guard let self, let prompt, let card else { return }
            // Claude's strip stays clear, so the user can still hand the page back while it asks.
            let strip = self.claudeTask == nil ? 0 : self.stage?.claudeBar.height ?? 0
            let place = { (origin: CGPoint) in
                promptLeading.constant = origin.x
                promptTop.constant = max(origin.y, strip + PromptPlacement.margin)
            }
            var click: CGPoint?
            if let asking, let under {
                prompt.layoutSubtreeIfNeeded()
                return place(PromptPlacement.origin(card: card.bounds.size, prompt: prompt.fittingSize,
                                                    under: BrowserWindow.box(under, of: asking.hostView, in: card)))
            }
            if let asking, let last = self.pageClick, last.page === asking, ProcessInfo.processInfo.systemUptime - last.at <= 5 {
                let point = card.convert(last.point, from: nil)
                click = CGPoint(x: point.x, y: card.isFlipped ? point.y : card.bounds.height - point.y)
            }
            prompt.layoutSubtreeIfNeeded()
            place(PromptPlacement.origin(card: card.bounds.size, prompt: prompt.fittingSize, click: click))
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
            let panels = [cardDialog?.view.shownPanel, claudeDialog?.view.shownPanel]
            return Toast.top(size, in: card, under: [permissionPrompt, findBar, stage?.hangPrompt.made] + panels + screenStrips.map { Optional($0) })
        }
        prompt.onShown = { [weak note] in note?.settle() }
        dialogs.view.onShown = { [weak note] in note?.settle() }
        toast = note
        let empty = Later<EmptyCard>({ [weak self] in
            let empty = EmptyCard()
            empty.onNewTab = { [weak self] in self?.app.newTab(nil) }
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
        let extensionNote = Later<ExtensionNote>({ ExtensionNote() })
        root.addSubview(extensionNote.slot)
        extensionNoteLater = extensionNote
        let extensionList = Later<ExtensionList>({ [weak self] in self?.makeExtensionList() ?? ExtensionList() })
        root.addSubview(extensionList.slot)
        extensionListLater = extensionList
        let list = TabSwitcherView()
        list.attach(to: root, over: root.card)
        list.onPick = { [weak self] id in self?.endSwitch(commit: true, choice: id) }
        switcherView = list
        let drop = SplitDropView()
        root.addSubview(drop)
        splitDropView = drop
        return note
    }

    func makeStage(root: ShellView, win: HushWindow, note: Toast) {
        stage = PageStage(card: root.card, window: win)
        stage?.onClaudeEnded = { [weak self] in
            MainActor.assumeIsolated { self?.claudePageEnded() }
        }
        stage?.onFocusBack = { [weak self] in self?.focusPage() }
        stage?.claudeDialogs = { [weak self] in self?.claudeDialogs() }
        stage?.asker = permissionPrompt
        stage?.claudeBar.onBack = { [weak self] in self?.leaveClaudePage() }
        stage?.claudeBar.onPause = { [weak self] in self?.pressClaudeBar() }
        stage?.claudeView.onTry = { [weak self] what in self?.claudeHint(what) }
        stage?.claudeView.rowMenu = { [weak self] in self?.claudeTask.flatMap { self?.claudeRowMenu($0) } }
        stage?.claudeBar.onDone = { [weak self] in self?.claudeAnswer(yes: true) }
        stage?.claudeBar.onCancel = { [weak self] in self?.claudeAnswer(yes: false) }
        stage?.claudeBar.onReject = { [weak self] in self?.claudeAnswer(yes: false) }
        stage?.claudeBar.onPick = { [weak self] index in self?.claudePick(index) }
        stage?.claudeBar.onPickerOpen = { [weak self] in self?.refreshClaudePage() }
        let full = FullScreenMode(shell: root, window: win, toast: note, testing: app.testing)
        full.isShown = { [weak self] in self?.page === $0 }
        full.onEnter = { [weak self] in self?.extensionPopups?.close("full screen") }
        full.onSolo = { [weak self] page in self?.stage?.solo = page }
        fullScreen = full
    }

    func wireWindowEvents(win: HushWindow, root: ShellView, bar: CommandBar) {
        let popups = ExtensionPopups(root: root, window: win)
        popups.below = bar
        popups.focusPage = { [weak self] in self?.focusPage() }
        extensionPopups = popups
        win.onKeyEquivalent = { [weak self] event in
            guard let self else { return false }
            if app.quitKey(event, toast: toast) { return true }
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
            self?.extensionListMouseDown(event)
            self?.paneClicked(event)
            self?.pageTouched(event)
        }
        win.onKeyDown = { [weak self] event in self?.pageTouched(event) }
        win.onFocus = { [weak self] responder in self?.stage?.keysWent(to: responder) }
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
            if flags.isEmpty, self?.closeExtensionListOnEscape() == true { return true }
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
            if flags.isEmpty, popups?.escape() == true { return true }
            // WebKit leaves full screen on an Escape the page gets, and the shield keeps every key from it.
            guard flags.isEmpty, self?.shieldFocused == true, self?.fullScreen?.active == true else { return false }
            self?.fullScreen?.end()
            return true
        }
    }

    func wireExtensionBar(_ toolbar: ToolbarView) {
        let extensions = toolbar.extensionBar
        extensions.onRun = { [weak self] id, anchor in
            guard let self, let browser = self.shownBrowser else { return }
            self.extensionPopups?.run(id, from: anchor, in: browser)
        }
        extensions.onMore = { [weak self] in self?.toggleExtensionList() }
        extensions.onUnpin = { [weak self] id in self?.shownBrowser?.unpin(id) }
        extensions.onManage = { [weak self] id in self?.openInNewTab(id.map { "\(HushEngine.extensionsPage)/?id=\($0)" } ?? HushEngine.extensionsPage) }
    }

    func showAtLaunch(_ win: HushWindow, focus sidebar: SidebarView) {
        // AppKit hands a new window's focus to its first text field and builds the field editor for it, so the sidebar holds focus until a page or a field takes it.
        win.makeFirstResponder(sidebar)
        // Only the window an update relaunched may stay hidden, so a private window opened later always comes to the front.
        let afterUpdate = isPrivate ? nil : options.afterUpdate
        if app.testing {
            win.placeOffscreen = true
            win.setFrameOrigin(NSPoint(x: -20000, y: 0))
            win.orderFrontRegardless()
            if (NSApp as? HushApplication)?.testKeyWindow == nil { app.actAsKey(win) } else { app.standInKey(win) }
        } else if afterUpdate == .hidden {
            Log.line("opened hidden after an update")
            if !NSApp.isHidden { NSApp.hide(nil) }
            win.orderFront(nil)
        } else if afterUpdate == .background {
            Log.line("opened behind the front app after an update")
            win.orderFront(nil)
        } else {
            win.makeKeyAndOrderFront(nil)
            NSApp.activate()
        }
    }
}
