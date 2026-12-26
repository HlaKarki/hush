import AppKit
import HushCore

// The engine orders a browser's window front and makes it key when one of its pages opens a popup, so an agent panel
// refuses both: it is the hidden window that owns a task's browser.
final class AgentPanel: NSPanel {
    // WebKit sends hover and focus only to a page whose window is key, so a hidden panel with pages reads as key to
    // the engine, the way Playwright's focus emulation treats a page.
    var readsKey = false { didSet { settleKey() } }
    private var claimsKey = false
    var reallyKey: Bool { super.isKeyWindow }
    override var isKeyWindow: Bool { claimsKey || super.isKeyWindow }

    // WebKit runs no animation frame in a window that isn't ordered in, so a lease on a hidden panel with pages says it is.
    var claimsOrderedIn = false
    var reallyVisible: Bool { super.isVisible }
    override var isVisible: Bool { claimsOrderedIn || super.isVisible }

    private func settleKey() {
        guard readsKey != claimsKey else { return }
        claimsKey = readsKey
        NotificationCenter.default.post(name: readsKey ? NSWindow.didBecomeKeyNotification : NSWindow.didResignKeyNotification, object: self)
    }

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }

    override func order(_ place: NSWindow.OrderingMode, relativeTo otherWin: Int) {
        guard place == .out else { return Log.line("kept \(title) hidden when the engine ordered it front") }
        super.order(place, relativeTo: otherWin)
    }

    override func orderFrontRegardless() {
        Log.line("kept \(title) hidden when the engine ordered it front")
    }

    override func makeKeyAndOrderFront(_ sender: Any?) {
        Log.line("kept \(title) hidden when the engine ordered it front")
    }

    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }

    override func performClose(_ sender: Any?) {}
}

// A task's pages live in a panel that stays offscreen, so agent work never shows, takes focus or joins Cmd+`.
@MainActor
final class AgentWindow {
    static let pageSize = NSSize(width: 1280, height: 800)
    let panel: AgentPanel
    let browser: HushBrowser
    let pageArea = NSView()
    private(set) var shown: HushPage?
    private weak var stage: PageStage?
    private weak var dialogs: PageDialogPresenter?
    var onPagesChanged: (() -> Void)?
    var allow = AllowList([])
    var handoffWaits: () -> Bool = { false }
    private var letThrough: Set<String> = []
    var onBlocked: ((URL) -> Void)?
    var onLanded: ((URL) -> Void)?
    var onRefused: ((PageRefusal) -> Void)?
    var onDownload: ((PageDownload) -> Void)?
    var onCrashed: ((HushPage, PageCrash) -> Void)?
    // Each page passes here before its first load, so a page hush-agent drives gets its scripts in time.
    var onTake: ((HushPage) -> Void)?
    // A page came into the card.
    var onShown: ((HushPage) -> Void)?
    private let downloads: URL
    private let profile: HushProfile
    private var rest: DispatchWorkItem?
    // The claim reads false while the task has no page, so a page born during a lease asks this instead.
    private var leased = false
    private var calls = 0
    private var sizes: [ObjectIdentifier: NSSize] = [:]

    init(engine: HushEngine, profile: HushProfile, id: String, title: String, downloads: URL, dialogs: PageDialogPresenter) {
        self.downloads = downloads
        self.profile = profile
        panel = AgentPanel(contentRect: NSRect(origin: NSPoint(x: -20000, y: 0), size: Self.pageSize),
                           styleMask: [.titled, .closable, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.isReleasedWhenClosed = false
        panel.hidesOnDeactivate = false
        panel.title = title
        let content = NSView(frame: NSRect(origin: .zero, size: Self.pageSize))
        pageArea.frame = NSRect(origin: .zero, size: Self.pageSize)
        pageArea.autoresizingMask = [.width, .height]
        content.addSubview(pageArea)
        panel.contentView = content
        self.dialogs = dialogs
        browser = engine.makeBrowser(profile, window: panel, id: id)
        // Tabs and popups an agent page opens arrive here, because the page asks for them in its own browser.
        browser.onNewPage = { [weak self] page, _, _, _ in
            guard let self else { return }
            self.take(page)
            // A new page is where the agent works next, so the card follows it while it shows the task.
            if self.isInCard { self.reveal(page) }
            self.onPagesChanged?()
        }
        browser.onPageClosed = { [weak self] page in
            guard let self else { return }
            // A later page can take a closed one's address, so its size goes with it.
            self.sizes[ObjectIdentifier(page)] = nil
            if page === self.shown {
                self.shown = nil
                if let next = self.pages.last {
                    self.shown = next
                    if self.isInCard { self.reveal(next) }
                } else if self.isInCard {
                    self.stage?.claudePagesEnded(self)
                    self.stage = nil
                }
            }
            // A lease only keeps pages drawing, so the last one's close ends it now rather than at the lease's end.
            if self.rest != nil, self.pages.isEmpty { self.endLease() }
            self.onPagesChanged?()
        }
    }

    var pages: [HushPage] { browser.pages }
    var isInCard: Bool { stage != nil }
    // The agent's actions are refused while a handoff waits, so on the shown page the one acting is the user.
    private var handoffOpen: Bool { isInCard && handoffWaits() }

    @discardableResult
    func open(_ url: URL) -> HushPage {
        let page = browser.makePage()
        take(page)
        page.load(url)
        if isInCard { reveal(page) }
        onPagesChanged?()
        return page
    }

    // The user needs the task's own page on screen, so its view moves into the card. It answers false when the page went
    // away before the move, so the card never hides the user's tab for a page it can't show.
    @discardableResult
    func lend(_ page: HushPage, to stage: PageStage) -> Bool {
        guard pages.contains(where: { $0 === page }) else { return false }
        self.stage = stage
        // The new page comes in first, since a page that leaves the card takes the user's keyboard with it.
        let old = shown
        shown = page
        stage.adoptClaudePage(page)
        if let old, old !== page { hold(old) }
        page.markVisible()
        lease(leased)
        onShown?(page)
        onPagesChanged?()
        return true
    }

    // Back to the user's tab: the page returns to its hidden window and the card shows the tab again. `quiet` keeps a task
    // switch from telling the shell the old task left.
    func takeBack(wakeFor seconds: TimeInterval? = nil, quiet: Bool = false) {
        guard isInCard else { return }
        let page = shown
        stage?.letGoClaudePage(self, quiet: quiet)
        stage = nil
        shown = nil
        if let page { hold(page) }
        wake(for: seconds ?? 30)
        onPagesChanged?()
    }

    // The card shows another of the task's pages, so its view swaps into the card and the old one waits in its window.
    private func reveal(_ page: HushPage) {
        guard let stage else { return }
        let old = shown
        shown = page
        stage.adoptClaudePage(page)
        if let old, old !== page { hold(old) }
        page.markVisible()
        onShown?(page)
        onPagesChanged?()
    }

    // Every page that leaves the card goes back to the task's hidden window, hidden.
    private func hold(_ page: HushPage) {
        page.hostView.isHidden = true
        page.hostView.removeFromSuperview()
        place(page)
        pageArea.addSubview(page.hostView)
    }

    func resize(_ page: HushPage, to size: NSSize) {
        sizes[ObjectIdentifier(page)] = size
        place(page)
    }

    // WebKit draws and takes input past the panel's edge, so a page larger than the panel needs no larger panel.
    private func place(_ page: HushPage) {
        page.hostView.autoresizingMask = []
        page.hostView.frame = NSRect(origin: .zero, size: sizes[ObjectIdentifier(page)] ?? Self.pageSize)
    }

    func wake(for seconds: TimeInterval) {
        for page in pages { page.holdVisible() }
        rest?.cancel()
        let rest = DispatchWorkItem { [weak self] in
            guard let self, self.calls == 0 else { return }
            self.endLease()
        }
        self.rest = rest
        lease(true)
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds, execute: rest)
    }

    // A page script can run past the lease, and a hidden page stops lazy loading without an error, so a call holds the lease open until it ends.
    func during<T>(_ seconds: TimeInterval, _ call: () async throws -> T) async throws -> T {
        calls += 1
        wake(for: seconds)
        defer {
            calls -= 1
            if !pages.isEmpty { wake(for: seconds) }
        }
        return try await call()
    }

    private func endLease() {
        rest?.cancel()
        rest = nil
        for page in pages {
            page.heldVisible = false
            page.settleVisibility()
        }
        lease(false)
    }

    // WebKit hides a page under a hidden view, so an open lease on the hidden panel shows every page's view.
    private func lease(_ open: Bool) {
        leased = open
        let claims = open && !isInCard && !pages.isEmpty
        // AppKit puts a new titled panel on a screen, so a panel that claims to be ordered in goes to x -20000 first.
        if claims || panel.claimsOrderedIn, !isInCard { panel.setFrameOrigin(NSPoint(x: -20000, y: 0)) }
        panel.claimsOrderedIn = claims
        for page in pages where page !== shown { page.hostView.isHidden = !claims }
    }

    // A never-shown window can still count as visible to the engine, so the hidden host is what lets an idle task page stop drawing.
    private func take(_ page: HushPage) {
        page.keepsPopupsInside = true
        profile.keepOutOfHistory(page)
        page.dialogs = dialogs
        page.allows = { [weak self] url in
            guard let self, !self.allow.allows(url) else { return true }
            if self.handoffOpen {
                if let host = url.host(), self.letThrough.insert(host).inserted { Log.line("a handoff let \(host) past the allow list") }
                return true
            }
            self.onBlocked?(url)
            return false
        }
        page.downloadsFolder = downloads
        page.savesForUser = { [weak self] in self?.handoffOpen ?? false }
        page.onChange = { [weak self] page in
            guard let self, let url = page.url else { return }
            self.onLanded?(url)
        }
        page.onRefused = { [weak self] in self?.onRefused?($0) }
        page.onDownload = { [weak self] in self?.onDownload?($0) }
        page.onCrash = { [weak self, weak page] crash in
            guard let self, let page else { return }
            self.onCrashed?(page, crash)
        }
        onTake?(page)
        panel.readsKey = true
        let host = page.hostView
        guard host.superview !== pageArea else { return }
        place(page)
        host.isHidden = true
        pageArea.addSubview(host)
        guard rest != nil else { return }
        page.holdVisible()
        if leased { lease(true) }
    }

    func close() {
        rest?.cancel()
        rest = nil
        panel.claimsOrderedIn = false
        if let stage {
            stage.letGoClaudePage(self)
            self.stage = nil
        }
        browser.closeAllPages()
        browser.close()
        panel.close()
    }
}
