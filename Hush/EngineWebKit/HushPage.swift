import AppKit
import HushCore
import os
import WebKit

enum TabAudio: String {
    case playing, muted
}

enum MediaControl: String {
    case play, pause, next, previous
}

// What a page needs to come back after its web view is gone: its address, title and WebKit's interaction state.
struct PageState: Codable {
    var url: URL?
    var title: String?
    var back = false
    var forward = false
    var data: Data?
    var forms: Data?
}

struct TracedLoad {
    let id: Int
    let began: TimeInterval
    let host: String?
    let origin: String?
    weak var navigation: WKNavigation?
    var committed: TimeInterval?
    var leftOrigin = false
}

// One web page on a WKWebView. The shell and the agent layer see pages only through this type.
// A sleeping page has no web view, only the state it had, and showing it builds a new one from that state.
@MainActor
final class HushPage: NSObject {
    // The agent layer reads the view from its own file, and only this file makes or drops one.
    private(set) var web: WKWebView?
    let profile: HushProfile
    // The browser that lists this page, so an extension's tab lookup needs no scan of every page.
    weak var browser: HushBrowser?
    // The state reads fall back on while there is no web view, and until the new one commits.
    var held: PageState?
    // sessionStorage ends with the session in every browser, so a sleep keeps its blob in memory and never in the saved state.
    private var heldStorage: Data?
    private let forms = PageForms()
    let network = PageNetwork()
    private var buildSoon: DispatchWorkItem?
    // The site's zoom, which the profile keeps per host. What the page shows is `zoom`.
    var zoomFactor: CGFloat = 1
    var ignoresPointer = false { didSet { (web as? PageWebView)?.ignoresPointer = ignoresPointer } }
    var screen: ScreenMode?
    var screenLayout: ScreenLayout?
    var screenChrome: PageScreenChrome?
    var screenArea: ScreenArea?
    var screenDock: ScreenDock?
    var screenOffset = CGPoint.zero
    var screenRubber: UInt?
    var onShownMoved: (() -> Void)?
    private static var sessions = 0
    let sessionID: Int
    var onChange: ((HushPage) -> Void)?
    var onStatus: ((HushPage) -> Void)?
    var onBackedOut: ((HushPage, _ from: String) -> Void)?
    private(set) var statusText = ""
    private(set) var security = PageSecurity.none
    // The page shows Hush's certificate warning at this address, with the certificate a Proceed would take.
    var warning: (url: URL, print: Data?)?
    // The page shows Hush's own page for a load that failed at this address.
    var failure: URL?
    // WebKit commits nothing for a load it can't show in a view that has no page yet, so the page keeps that address as Chromium's error page does.
    var unreached: URL?
    private var watchers: [NSKeyValueObservation] = []
    // A hidden tab has no presenter, so its sign-ins wait and show one at a time once the tab does.
    weak var dialogs: PageDialogPresenter? {
        didSet {
            if dialogs !== oldValue, let presented {
                oldValue?.withdraw(from: self)
                dialogs?.present(presented.dialog, from: self, reply: presented.reply)
            }
            nextSignIn()
        }
    }
    private var presented: (dialog: PageDialog, reply: (PageDialogAnswer) -> Void)?
    var openDialog: DialogTicket?
    // Kept off the dialog itself, so an agent never reads what the user typed.
    var promptDraft: String?
    var signIns: [SignIn] = []
    private var openSignIn: SignIn?
    struct SignIn {
        let site: String
        let secure: Bool
        let proxy: Bool
        let answer: @MainActor (URLSession.AuthChallengeDisposition, URLCredential?) -> Void
    }
    // A load between its start and its commit still shows the old document, so an eval waits for the new one.
    var pendingCommit = false
    var loadBegan: TimeInterval?
    var loadCommitted: TimeInterval?
    var traced: TracedLoad?
    static var tracedLoads = 0
    // WebKit forgets the pid before it reports the end, so the page keeps the one it last committed in.
    var tracedProcess: Int32 = 0
    // Pages that share a content process each commit in it and each hear of its end, so the record of noted pids spans the engine.
    static var tracedProcesses: Set<Int32> = []
    var commitWaiters: [CheckedContinuation<Void, Never>] = []
    weak var permissions: PagePermissionPresenter?
    var appLink: AppLinkAsk?
    var appLinkAsked = false
    var siteAsk: SiteAsk?
    var fileChooser: FileChooser?
    var heldPopups: [HeldPopup] = []
    weak var fullScreen: PageFullScreenPresenter?
    weak var back: PageBackPresenter?
    // The browser sets these, so a page this page opens lands in the same browser and the shell hears of it.
    // A nil configuration means a page of the browser's own making, since only createWebView hands one over.
    var makeOpened: ((WKWebViewConfiguration?) -> HushPage?)?
    var makePopup: ((WKWebViewConfiguration, _ size: NSSize?) -> HushPage?)?
    var opened: ((HushPage, _ foreground: Bool, _ opener: HushPage?, _ opening: PageOpening) -> Void)?
    var closed: ((HushPage) -> Void)?
    var inTabs: (() -> Bool)?
    var peeksLink: ((_ url: URL, _ anySite: Bool) -> Bool)?
    var heldVisible = false
    func holdVisible() { heldVisible = true }
    var keepsPopupsInside = false
    var allows: ((URL) -> Bool)?
    var onRefused: ((PageRefusal) -> Void)? {
        didSet { if onRefused != nil, let web { LocationDeny.shared.prepare(web) } }
    }
    // The user has this task page, so it asks them what their own tabs ask.
    var isUsers = false
    // Nil on a page that asks the user, so whatever finds it set turns the ask down and tells the task.
    var refuse: ((PageRefusal) -> Void)? { isUsers ? nil : onRefused }
    var downloadsFolder: URL?
    var savesForUser: (() -> Bool)?
    // What savesForUser said as the last load started, keyed by main frame, so a frame's load can't answer for the page's.
    var savedForUserAtStart: [Bool: Bool] = [:]
    var onDownload: ((PageDownload) -> Void)?
    var onNavigation: ((_ phase: String, _ error: Error?) -> Void)?
    var agentRig: AgentRig?
    var lent = false
    // A lend's end can't take its scripts out while a dialog holds the page, so it waits here for the answer.
    var afterDialog: [() -> Void] = []
    weak var webDialogs: PageWebDialogPresenter?
    var webDialog: PageWebDialog?
    var inspected: DevToolsPanel?
    var inspectorArmed = false
    // WebKit holds the inspector's delegate weakly, so the page keeps the watch a test's connect sets.
    var frontendWatch: FrontendWatch?
    weak var pipPresenter: PagePiPPresenter?
    let pipState = PagePiPState()
    var pip: PagePiP? { pipState.shown }
    var media = PageMedia()
    var favicon: NSImage?
    // Whether this document's icon pick has ended, so a same-site row keeps its old icon only until then.
    var iconPicked = false
    var icons = IconState()
    // A failure may name a load older than the one the page shows, so only a failure of the shown load ends its pick.
    weak var shownNavigation: WKNavigation?
    private(set) var closing = false
    var siteSheet = false
    private var thumbnailReady: ((NSImage) -> Void)?
    var requested: URL?
    var ownPageAsked: URL?
    var typedLoad: URL?
    // The one view-source address Hush itself sent this page to, which the policy lets through.
    var sourceLoad: URL?
    private var muted = false
    var pageFullScreen = false
    var lastFind = ""
    var findActive = 0
    var findDone: (text: String, forward: Bool, fresh: Bool, done: (Int, Int, Bool) -> Void)?

    // WebKit loads a createWebView request into the view it gets back, so a page made for one builds its view at once.
    init(configuration: WKWebViewConfiguration, profile: HushProfile) {
        Self.sessions += 1
        sessionID = Self.sessions
        self.profile = profile
        super.init()
        profile.follow(self)
        build(configuration, state: nil)
    }

    // A page from saved state builds its view on the next turn, so a caller can put it to sleep first and it never loads.
    init(profile: HushProfile, state: PageState) {
        Self.sessions += 1
        sessionID = Self.sessions
        self.profile = profile
        held = state
        super.init()
        profile.follow(self)
        let soon = DispatchWorkItem { [weak self] in
            guard let self, web == nil, !asleep, !closing else { return }
            rebuild()
        }
        buildSoon = soon
        DispatchQueue.main.async(execute: soon)
    }

    @discardableResult
    private func build(_ configuration: WKWebViewConfiguration, state: PageState?) -> WKWebView {
        let made = PageWebView(frame: hostView.bounds, configuration: configuration)
        made.owner = self
        made.navigationDelegate = self
        made.uiDelegate = self
        // A swipe shows Chromium's arrow in place of WebKit's sliding page, so WebKit's gesture is off and the view steps through Hush's own Back (PageSwipe.swift).
        made.allowsBackForwardNavigationGestures = false
        made.allowsMagnification = true
        PageOcclusion.settle(made, testing: profile.testing, driven: false)
        watchers = [
            made.observe(\.title) { [weak self] _, _ in DispatchQueue.main.async { self?.titleChanged() } },
            made.observe(\.url) { [weak self] _, _ in self?.changeSoon(.property) },
            made.observe(\.isLoading) { [weak self] _, _ in self?.changeSoon(.property) },
            made.observe(\.estimatedProgress) { [weak self] _, _ in self?.changeSoon(.progress) },
            made.observe(\.canGoBack) { [weak self] _, _ in self?.changeSoon(.property) },
            made.observe(\.hasOnlySecureContent) { [weak self] _, _ in DispatchQueue.main.async { self?.securityChanged() } },
        ]
        made.addObserver(self, forKeyPath: Self.audioKey, options: [.new], context: nil)
        WebKitSPI.setFindDelegate.send(made, self)
        if muted { WebKitSPI.setPageMuted.set(made, 1 as UInt) }
        WebKitSPI.setAddsVisitedLinks.set(made, (profile.isOffRecord(self) ? 0 : 1) as UInt)
        settleBackdrop(made, committed: nil)
        web = made
        made.ignoresPointer = ignoresPointer
        seat(made)
        applyAgent(reload: false)
        SiteNoteCenter.shared.watch(made, page: self)
        if onRefused != nil { LocationDeny.shared.prepare(made) }
        agentAttach(made)
        forms.attach(made, restoring: state?.forms)
        sourceLoad = state?.url.flatMap { $0.scheme == PageSource.scheme ? $0 : nil }
        // A tab saved on a page's old chrome:// name holds an entry no view serves, so it loads the page fresh.
        if let data = state?.data, !OwnPages.renamed(state?.url) {
            // The view goes to its restored entry a turn later, so an eval waits for that document as it does after a load.
            pendingCommit = true
            restoringStorage(made) { $0.interactionState = data }
        } else if let url = state?.url {
            restoringStorage(made) { [weak self] _ in self?.load(url) }
        }
        return made
    }

    // A restore beats the view's first load by chance and a sleep keeps its state, so only a test sets these to hold the restore and drop the state.
    static var restoreHold: TimeInterval = 0
    static var sleepKeepsState = true

    // A view that loads before its restore lands starts with empty sessionStorage, so its first entry waits for the restore.
    private func restoringStorage(_ made: WKWebView, then go: @escaping (WKWebView) -> Void) {
        guard #available(macOS 26.0, *), let storage = heldStorage else { return go(made) }
        let ask = { [weak self, weak made] in
            guard let made else { return }
            // A restore that never answers would leave the page blank, so the load goes on without it after 1 s.
            Race.first(within: 1, else: { "gave no answer within 1 s" as String? }, { done in
                made.restoreData(storage) { error in done((error as NSError?).map { "failed with \($0.domain) \($0.code)" }) }
            }, then: { [weak self, weak made] why in
                // A page that closed or slept again meanwhile has another view or none, so this one stays empty.
                guard let self, let made, web === made, !closing, !asleep else { return }
                heldStorage = nil
                if let why { Log.line("page woke without its sessionStorage, since WebKit's restore \(why)") }
                go(made)
            })
        }
        guard Self.restoreHold > 0 else { return ask() }
        Log.line("page restore: a test holds it \(Self.restoreHold) s")
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.restoreHold) { ask() }
    }

    private func tearDown(_ view: WKWebView) {
        pipEnded()
        forgetPiPFrames()
        detachInspector(view)
        agentDetach(view)
        view.stopLoading()
        view.navigationDelegate = nil
        view.uiDelegate = nil
        view.removeObserver(self, forKeyPath: Self.audioKey)
        watchers = []
        view.removeFromSuperview()
        SiteNoteCenter.shared.unwatch(view)
        dropAsks()
        forms.detach(view)
        if web === view { web = nil }
        isAudible = false
        media = PageMedia()
        findDone = nil
        statusText = ""
        pageFullScreen = false
        commitSettled()
    }

    // A new view on the profile's own configuration, since one handed over by createWebView ties it to its opener's process.
    private func rebuild() {
        buildSoon?.cancel()
        buildSoon = nil
        asleep = false
        build(profile.extensions.configuration(for: held?.url, in: profile), state: held)
        onChange?(self)
    }

    // An extension's page loads only in a view made for it, so a load that crosses between one and the web takes a new view.
    private func swapView(for url: URL) {
        guard let old = web else { return }
        tearDown(old)
        build(profile.extensions.configuration(for: url, in: profile), state: PageState(url: url))
        onChange?(self)
    }

    // A new view starts with no history, so a tab that has some stays where it is and the address opens in a new tab.
    func cross(to url: URL) {
        let hasHistory = web?.backForwardList.currentItem != nil || held?.data != nil
        // An agent drives a task's page by its id, so that page takes the address itself.
        guard hasHistory, !keepsPopupsInside, let page = makeOpened?(nil) else { return swapView(for: url) }
        page.load(url)
        opened?(page, visibility != "hidden", self, .tab)
    }

    // The state a sleep, a close or a quit keeps, which a new view takes back with its history, scroll and form text.
    var savedState: PageState {
        guard let web else { return held ?? PageState(url: requested) }
        return PageState(url: web.url ?? requested ?? held?.url, title: title, back: web.canGoBack, forward: web.canGoForward,
                         data: web.interactionState as? Data, forms: forms.saved)
    }

    // A value a script set tells Hush nothing, so a close that keeps the page reads its fields first.
    func readForms() async {
        guard let web, !closing, !hung, openDialog == nil else { return }
        await forms.read(from: web, within: 1)
    }

    private static let audioKey = "_isPlayingAudio"

    override func observeValue(forKeyPath keyPath: String?, of object: Any?, change: [NSKeyValueChangeKey: Any]?,
                               context: UnsafeMutableRawPointer?) {
        guard keyPath == Self.audioKey else { return }
        let playing = (change?[.newKey] as? NSNumber)?.boolValue ?? false
        DispatchQueue.main.async { [weak self] in
            guard let self, isAudible != playing else { return }
            isAudible = playing
            if !playing { media.heard = ProcessInfo.processInfo.systemUptime }
            onChange?(self)
        }
    }

    private enum Change: Int { case property, progress }

    // A load changes several properties in one turn and its progress many times, so each kind is read once per turn.
    nonisolated private let pending = OSAllocatedUnfairLock(initialState: Set<Change>())

    // Only the shell's load glow follows the progress, so the extensions and the agent hear nothing of it.
    nonisolated private func changeSoon(_ kind: Change) {
        guard pending.withLock({ $0.insert(kind).inserted }) else { return }
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            pending.withLock { _ = $0.remove(kind) }
            if kind == .property { propertyChanged() } else { onChange?(self) }
        }
    }

    private func propertyChanged() {
        if let web, let url = web.url { shown = (url, web.title) }
        tellExtensions()
        onChange?(self)
        agentRig?.noteAddress()
    }

    private func titleChanged() {
        if let url, let title = ownTitle, !title.isEmpty, failure == nil { profile.titled(self, url: url, title: title) }
        if let web, let url = web.url { shown = (url, web.title) }
        tellExtensions()
        onChange?(self)
    }

    private var told: (url: URL?, title: String?, loading: Bool) = (nil, nil, false)

    private func tellExtensions() {
        let now = (url: url, title: title, loading: isLoading)
        var changed: WKWebExtension.TabChangedProperties = []
        if now.url != told.url { changed.insert(.URL) }
        if now.title != told.title { changed.insert(.title) }
        if now.loading != told.loading { changed.insert(.loading) }
        told = now
        profile.extensions.tabChanged(self, changed)
    }

    // WebKit forgets the address and title once the content process ends, so a crashed page shows the last ones it had.
    private var shown: (url: URL, title: String?)?

    func securityChanged() {
        let next: PageSecurity
        if failure != nil {
            next = .none
        } else if warning != nil || profile.certs.proceeded(at: url) {
            next = .insecure
        } else if let url, url.scheme == "https" {
            next = web?.hasOnlySecureContent == true ? .secure : .insecure
        } else if let url, url.scheme == "http", !["localhost", "127.0.0.1"].contains(url.host() ?? "") {
            next = .insecure
        } else {
            next = .none
        }
        guard next != security else { return }
        security = next
        onChange?(self)
    }

    // A file WebKit shows in a document of its own type keeps the name its response gave, which Chromium titles and saves it by.
    var mainFile: (mime: String, name: String, url: URL?)?
    // A page back from WebKit's cache may ask no response policy, so the last response counts only while the page shows its address.
    var shownFile: (mime: String, name: String)? {
        guard let file = mainFile, let url, let at = file.url, at.withoutFragment == url.withoutFragment else { return nil }
        return (file.mime, file.name)
    }
    private var committedURL: URL? { web.flatMap { WebKitSPI.committedURL.object($0) as? URL } }
    var url: URL? { stayed || leaveAsked ? committedURL : web?.url ?? unreached ?? held?.url }
    var address: URL? { url ?? requested }
    // A load that hasn't committed yet keeps no title, so only a committed page with none shows its address.
    var title: String? { ownTitle ?? committedURL.map(UntitledTitle.of) }
    // History keeps a page's own title, so a page with none keeps none there as in Chromium.
    var ownTitle: String? {
        if let title = web?.title, !title.isEmpty { return title }
        if let unreached { return unreached.absoluteString }
        if let title = held?.title, !title.isEmpty { return title }
        if displays(WebKitSPI.isDisplayingPDF), let name = shownFile?.name, !name.isEmpty { return name }
        return standaloneFile ? url.flatMap(MediaName.of) : nil
    }

    // WebKit titles a lone video, audio or image file late or never, so the row names the file as Safari's tab does.
    private var standaloneFile: Bool {
        [WebKitSPI.isDisplayingStandaloneMedia, WebKitSPI.isDisplayingStandaloneImage, WebKitSPI.isDisplayingPDF].contains(where: displays)
    }

    func displays(_ spi: SPI) -> Bool { web.flatMap { spi.bool($0) } ?? false }
    var isLoading: Bool { !stayed && !starting && web?.isLoading == true }
    // WebKit calls a new page loading inside the load call, so its first load starts a turn later and the glow slides in as a new one.
    private var starting = false
    var loadProgress: Double { stayed ? 1 : web?.estimatedProgress ?? 1 }
    // WebKit keeps the address a page declined to leave for as its url and loading state, so the page reads its committed address
    // while WebKit still shows that one.
    var stayedFor: URL?
    private var stayed: Bool { stayedFor != nil && web?.url == stayedFor }
    // WebKit takes the address it asks to leave for as its url before the user answers, where Chromium keeps the page's own.
    var leaveAsked = false
    var leaveCheck = 0
    var leaving: (() -> Void)?
    var leaveShown = false
    // WebKit keeps a page in its process for a load within one non-http scheme, like one file to another, so its own ask for a load the user left for answers Leave.
    var leaveGranted = false
    var hasFocus: Bool {
        guard let web, let responder = web.window?.firstResponder as? NSView else { return false }
        return responder === web || responder.isDescendant(of: web)
    }
    var canGoBack: Bool { web?.canGoBack ?? held?.back ?? false }
    var canGoForward: Bool { web?.canGoForward ?? held?.forward ?? false }

    struct HistoryEntry {
        let title: String?
        let url: URL?
        fileprivate let item: WKBackForwardListItem
    }

    // A sleeping page's history lives in its saved state, so its menu lists nothing until it wakes.
    var backHistory: [HistoryEntry] { web?.backForwardList.backList.reversed().map(Self.entry) ?? [] }
    var forwardHistory: [HistoryEntry] { web?.backForwardList.forwardList.map(Self.entry) ?? [] }

    private static func entry(_ item: WKBackForwardListItem) -> HistoryEntry {
        HistoryEntry(title: item.title, url: item.url, item: item)
    }

    func go(to entry: HistoryEntry) { leaveFirst(for: entry.item.url) { [weak self] in self?.web?.go(to: entry.item) } }

    // WebKit reads only an ordered in window and an unhidden view while its occlusion check is off, so this answers as the page hears it.
    var visibility: String {
        guard let web, let window = web.window, window.isVisible, !web.isHiddenOrHasHiddenAncestor else { return "hidden" }
        guard PageOcclusion.detects(web) != false else { return "visible" }
        return window.occlusionState.contains(.visible) ? "visible" : "occluded"
    }

    // A load into a sleeping page wakes it on the new address, with the history it had.
    func start(_ url: URL) {
        let url = ownPage(for: url)
        if web == nil, !closing { rebuild() }
        guard let current = web else { return }
        if url.scheme == "chrome", url.host() == "kill" { return kill(url) }
        // The address opens in another view, so this one keeps no pass that a site's later move could use.
        if !profile.extensions.fits(current, url) {
            ownPageAsked = nil
            return cross(to: url)
        }
        // WebKit waits on a hung content process before it leaves its page, where Chromium leaves a hung renderer, so the page leaves the process first.
        if hung {
            hung = false
            hangCheck?.cancel()
            Log.line("page left while it didn't respond at \(profile.logged(url.host() ?? "a blank page"))")
            leaveProcess(current, for: url)
        }
        guard let web else { return }
        // WebKit starts the navigation a turn later, so an eval right after this would run in the old document without the mark.
        if !Self.sameDocument(url, web.url) { pendingCommit = true }
        stayedFor = nil
        requested = url
        typedLoad = url
        sourceLoad = url.scheme == PageSource.scheme ? url : nil
        if web.url == nil, !web.isLoading {
            starting = true
            DispatchQueue.main.async { [weak self] in
                self?.starting = false
                self?.propertyChanged()
            }
        }
        if url.isFileURL {
            web.loadFileURL(url, allowingReadAccessTo: url.deletingLastPathComponent())
        } else {
            web.load(URLRequest(url: url))
        }
    }

    private static func sameDocument(_ url: URL, _ current: URL?) -> Bool {
        guard let current, url.fragment != nil else { return false }
        return url.withoutFragment == current.withoutFragment
    }

    // Chromium ends a page's renderer for chrome://kill before any load starts, so WebKit's content process ends the same way.
    private func kill(_ url: URL) {
        guard let web else { return }
        if self.url == nil { requested = URL(string: "chrome://kill/") ?? url }
        let pid = contentProcess
        // The resetting kill reports the end before it returns, so the page tells why first.
        processEnded(pid == 0 ? "it had no content process to end" : "its content process was killed")
        if pid != 0 { Self.endProcess(web) }
    }

    var contentProcess: Int32 { web.map(Self.processID) ?? 0 }

    func reportProcessEnd(reason: Int) {
        if let web { processTerminated(web, reason: reason) }
    }

    // WebKit runs a page's opener and the pages it opened in its content process, so a busy page that shares it moves to a new view with its history.
    func leaveProcess(_ old: WKWebView, for target: URL?) {
        let pid = Self.processID(old)
        let others = PageWebView.live.allObjects.filter { $0 !== old && $0.owner?.web === $0 && Self.processID($0) == pid }
        guard pid > 0, !others.isEmpty else {
            leavingHung = true
            Log.line("page ended its content process \(pid)")
            return Self.endProcess(old)
        }
        let restore = WebKitSPI.restoreSessionState
        let session = restore.present ? WebKitSPI.sessionState.object(old) : nil
        tearDown(old)
        let made = build(profile.extensions.configuration(for: target, in: profile), state: nil)
        // The back list comes back without a load, so the target's load adds its entry after the page it leaves.
        if let session {
            typealias Call = @convention(c) (AnyObject, Selector, AnyObject, Bool) -> AnyObject?
            _ = restore.imp(made, as: Call.self)?(made, restore.selector, session, false)
        }
        Log.line("page left its content process \(pid) to the \(others.count) other \(others.count == 1 ? "page" : "pages") it runs")
        onChange?(self)
    }

    private static func processID(_ web: WKWebView) -> Int32 {
        WebKitSPI.webProcessIdentifier.int32(web) ?? 0
    }

    // A plain kill leaves the view sending to the dead process, so a reload after it never loads, and the reset makes the next load start one.
    private static func endProcess(_ web: WKWebView) {
        WebKitSPI.killProcessAndReset.call(web)
    }

    func processEnded(_ why: String, _ gone: PageCrash = .crashed) {
        guard crash == nil else { return }
        hung = false
        hangCheck?.cancel()
        crash = gone
        // The resetting kill forgets the address after its terminate call, so the page keeps the last one it showed either way.
        if let shown { held = PageState(url: shown.url, title: shown.title) }
        Log.line("page crashed (\(gone.rawValue)) at \(profile.logged(address?.absoluteString ?? "a blank page")), \(why)")
        pipEnded()
        forgetPiPFrames()
        onCrash?(gone)
        onChange?(self)
    }

    // A reload on the same site waits on the hung content process, so a hung page's process goes first.
    func reload(bypassingCache: Bool = false) {
        // Chromium forgets the icons that answered 404 on a reload past the cache, so Shift+Cmd+R asks for them again.
        if bypassingCache { profile.forgetMissingIcons() }
        if web == nil { return wake() }
        guard let web else { return }
        if hung {
            hung = false
            hangCheck?.cancel()
            reloadWhenGone = bypassingCache
            Self.endProcess(web)
            DispatchQueue.main.async { [weak self] in self?.reloadAfterKill() }
            return
        }
        crash = nil
        // WebKit's reload of a failed page in another site's process adds an entry, so another try takes the failed page's own.
        if let failure, Self.unreachable(web) == failure {
            originAfterCommit = bypassingCache
            // WebKit keeps a web page from sending itself to a file, so a file's next try loads it the way Cmd+L does.
            if failure.isFileURL { return start(failure) }
            return web.callAsyncJavaScript("location.replace(address)", arguments: ["address": failure.absoluteString], in: nil, in: .page) { _ in }
        }
        // An ended process keeps the page's history, so WebKit's reload starts a new one on the current entry.
        if web.backForwardList.currentItem == nil, let requested { return load(requested) }
        if bypassingCache { web.reloadFromOrigin() } else { web.reload() }
    }

    // WebKit names the link under the pointer through its private UI delegate, the way Safari's status bar reads it.
    @objc(_webView:mouseDidMoveOverElement:withFlags:userInfo:)
    func pointerOver(_ webView: WKWebView, element: NSObject?, flags: UInt, userInfo: Any?) {
        let link = element.flatMap { WebKitSPI.absoluteLinkURL.object($0) as? URL }
        // Chromium's status bubble leaves out http:// and keeps every other scheme.
        let text = link.map { $0.scheme == "http" ? String($0.absoluteString.dropFirst("http://".count)) : $0.absoluteString } ?? ""
        guard text != statusText else { return }
        statusText = text
        onStatus?(self)
    }

    // WebKit sends a build no webRequest event for a load its rules blocked and names each block only to the navigation delegate, so the page hands it on.
    @objc(_webView:contentRuleListWithIdentifier:performedAction:forURL:)
    func ruleActed(_ webView: WKWebView, list: String, action: NSObject, url: URL) {
        guard WebKitSPI.blockedLoad.bool(action) == true else { return }
        ProfileExtensions.host(of: webView.configuration.webExtensionController)?.blocked(url, by: list, on: self)
    }

    // WebKit's webNavigation fires nothing for a page's own pushState, so the page names it for chrome.webNavigation.onHistoryStateUpdated.
    // WebKit numbers them 0 for an anchor, 1 push, 2 replace and 3 a pop, and an anchor jump sends a pop too since it fires popstate,
    // so a pop that only moves the # goes where Chrome sends it, to onReferenceFragmentUpdated, which the face doesn't build.
    @objc(_webView:navigation:didSameDocumentNavigation:)
    func sameDocument(_ webView: WKWebView, navigation: WKNavigation?, kind: Int) {
        let before = documentURL
        documentURL = webView.url
        guard (1...3).contains(kind), let url = webView.url else { return }
        if kind == 3, let before, url.withoutFragment == before.withoutFragment, url != before { return }
        ProfileExtensions.host(of: webView.configuration.webExtensionController)?
            .historyStateUpdated(on: self, to: url, kind: kind == 3 ? "pop" : kind == 1 ? "push" : "replace")
    }

    // debug.close closes the page the way its own window.close() does.
    func closeAsClient() async throws {
        Log.line("page closed by the test at \(profile.logged(url?.host() ?? "a blank page"))")
        closed?(self)
    }

    // A test can't move the user's pointer, so it hands a page point here as the mouse move the web view would get.
    func movePointer(to point: CGPoint) async throws {
        guard let web, let window = web.window else { throw PageError("the page shows in no window") }
        let scale = CGFloat(zoom)
        let inView = NSPoint(x: point.x * scale, y: web.isFlipped ? point.y * scale : web.bounds.height - point.y * scale)
        guard let event = NSEvent.mouseEvent(with: .mouseMoved, location: web.convert(inView, to: nil), modifierFlags: [],
                                             timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                                             context: nil, eventNumber: 0, clickCount: 0, pressure: 0) else {
            throw PageError("no mouse move event")
        }
        // WKWebView takes mouse moves only through its tracking areas' observer and drops one sent to mouseMoved:, so the move goes
        // through the testing call WebKit's own API tests use.
        guard WebKitSPI.simulateMouseMove.present else { throw PageError("this WebKit has no _simulateMouseMove:") }
        WebKitSPI.simulateMouseMove.send(web, event)
    }

    var zoom: Double { screenLayout?.zoom ?? Double(zoomFactor) }
    // A page with no host zooms alone, since the profile keeps a zoom per host.
    func setZoom(_ factor: Double) {
        guard let host = url?.host() else { return showZoom(factor) }
        profile.setZoom(factor, for: host)
    }
    func siteZoomChanged() { showZoom(profile.zoom(for: url)) }
    private func showZoom(_ factor: Double) {
        guard abs(Double(zoomFactor) - factor) > 0.0001 else { return }
        zoomFactor = CGFloat(factor)
        applyZoom()
        profile.extensions.tabChanged(self, .zoomFactor)
        onChange?(self)
    }
    func resetZoom() { setZoom(1) }

    var lifecycle: String { crash != nil ? "crashed" : hung ? "hung" : asleep ? "discarded" : "alive" }
    var crash: PageCrash?
    var hung = false
    var hangCheck: DispatchSourceTimer?
    var reloadWhenGone: Bool?
    var leavingHung = false
    var originAfterCommit = false
    var isHung: Bool { hung }
    var onCrash: ((PageCrash) -> Void)?
    private(set) var asleep = false
    private var wakes = 0
    var commits = 0
    // The address before a same-document step, so a pop that only moved the # tells itself apart.
    var documentURL: URL?
    var committed: Bool { commits > 0 }
    var onLoadStart: (() -> Void)?
    var onWantsFront: ((HushPage) -> Void)?
    private(set) var isAudible = false
    var typed: (at: TimeInterval, url: URL?)?
    var audio: TabAudio? { muted ? .muted : isAudible ? .playing : nil }

    func setMuted(_ muted: Bool) {
        self.muted = muted
        // WebKit's media muted state is a bit set, and 1 mutes the page's audio.
        if let web { WebKitSPI.setPageMuted.set(web, (muted || PageWebView.silent ? 1 : 0) as UInt) }
        onChange?(self)
    }

    // A page's window.print() holds its script until the preview ends, so a page with a print up counts as holding a dialog.
    var holdsDialog: Bool { openDialog != nil || webDialog != nil || !signIns.isEmpty }
    var holdsScriptDialog: Bool { presented.map { [.alert, .confirm, .prompt].contains($0.dialog.kind) } ?? false }

    // Sleep drops the web view and its process and keeps the page's state, so the page comes back where it was when it shows.
    // A page with text typed into a field stays awake, the way Chromium refuses to discard one with form edits.
    // A page an agent drives stays awake too, the way Chromium refuses a discard while a CDP client is attached.
    func discard(done: @escaping (_ slept: Bool) -> Void) {
        guard canSleep else { return done(false) }
        guard let web else {
            buildSoon?.cancel()
            buildSoon = nil
            asleep = true
            onChange?(self)
            return done(true)
        }
        // A busy page can take seconds to answer, so every step checks that nobody opened its tab in between.
        let before = wakes
        Task { [weak self] in
            let edits = await self?.forms.edited(in: web)
            guard let self, self.web === web, wakes == before, canSleep, edits == false else { return done(false) }
            await forms.read(from: web, within: 1)
            guard self.web === web, wakes == before, canSleep else { return done(false) }
            let storage = await keptStorage(of: web)
            guard self.web === web, wakes == before, canSleep else { return done(false) }
            held = savedState
            if !Self.sleepKeepsState { held?.data = nil }
            heldStorage = storage
            tearDown(web)
            asleep = true
            Log.line("page slept at \(profile.logged(held?.url?.host() ?? "a blank page"))\(held?.data == nil ? " with no state to wake from" : "")")
            onChange?(self)
            done(true)
        }
    }

    private var canSleep: Bool {
        !closing && !asleep && !lent && openDialog == nil && agentRig == nil && !media.keepsAwake && webDialog == nil && !inspectorShows
    }

    // A view whose restore is still on its way holds none of the page's storage yet, so the blob it waits on is the one to keep.
    private func keptStorage(of web: WKWebView) async -> Data? {
        if let heldStorage { return heldStorage }
        guard #available(macOS 26.0, *) else { return nil }
        let (data, why) = await Self.storage(of: web, within: 1)
        if let why { Log.line("page slept without its sessionStorage, since WebKit's fetch \(why)") }
        return data
    }

    // A fetch that never answers would hold the sleep forever, so the wait ends at `seconds` and the page sleeps without it.
    @available(macOS 26.0, *)
    private static func storage(of web: WKWebView, within seconds: TimeInterval) async -> (Data?, String?) {
        await Race.first(within: seconds, else: { () -> (Data?, String?) in (nil, "gave no answer within \(Int(seconds)) s") }, { done in
            web.fetchData(of: .sessionStorage) { data, error in
                if let error = error as NSError? { return done((nil, "failed with \(error.domain) \(error.code)")) }
                done((data, data?.isEmpty == false ? nil : "gave nothing"))
            }
        })
    }

    func wake() {
        wakes += 1
        if web == nil, !closing { return rebuild() }
        if crash != nil { reload() }
    }

    // A woken page always loads, seen or not.
    func wakeUnseen() {
        guard asleep else { return }
        wake()
    }

    func goBack() { leaveFirst(for: web?.backForwardList.backItem?.url) { [weak self] in self?.web?.goBack() } }
    func stop() { web?.stopLoading() }
    func viewSource() {
        guard let url, let source = PageSource.address(for: url) else { return }
        openSeparately(source, foreground: true, opening: .tab)
    }
    var canViewSource: Bool { url.flatMap(PageSource.address) != nil }
    func goForward() { leaveFirst(for: web?.backForwardList.forwardItem?.url) { [weak self] in self?.web?.goForward() } }

    var closeAsk: ((Bool) -> Void)?
    var closeCheck = 0
    var closeTried = false
    var closeShown = false


    // The close callback comes a turn later, as the engine's would, so a browser that already dropped the page hears nothing twice.
    func close() {
        guard !closing else { return }
        letGo()
        buildSoon?.cancel()
        buildSoon = nil
        // The view outlives the close by 0.5 s for its unload, so its inspector goes now.
        if let web { detachInspector(web); closeView(web) }
        hostView.removeFromSuperview()
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            closed?(self)
        }
    }

    // WebKit runs a closed page's pagehide and unload only while its view lives on, so the view goes 0.5 s after `_close`.
    private func closeView(_ view: WKWebView) {
        guard WebKitSPI.close.present else { return tearDown(view) }
        WebKitSPI.close.call(view)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [self] in tearDown(view) }
    }

    func letGo() {
        closing = true
        dropSignIns()
        if let presented {
            dialogs?.withdraw(from: self)
            presented.reply(.cancel)
        }
        dropAsks()
        dropPrint()
        permissions?.dropAsk(from: self)
        dropThumbnail()
    }

    // The shell places this view, which outlives each web view a sleep drops and a wake builds.
    private let backdrop = PageBackdrop(frame: NSRect(x: 0, y: 0, width: 800, height: 600))
    var hostView: NSView { backdrop }

    // WebKit draws white before a first commit and on about:blank, so the view stays clear until a real page commits and the card's dark blank shows through.
    func settleBackdrop(_ view: WKWebView, committed: URL?) {
        let blank = committed?.absoluteString == "about:blank"
        WebKitSPI.setDrawsBackground.set(view, (committed == nil || blank ? 0 : 1) as UInt)
        backdrop.blank = blank
    }

    // A page on about:blank or before its first commit has no picture of its own, so the card shows its own backdrop.
    func showBlankBackdrop() { backdrop.blank = true }

    // A page that came back while hidden reports nothing, so a hung page looks again when it shows.
    func markVisible() {
        profile.extensions.shown(self)
        printShown()
        guard hung else { return }
        ping { [weak self] answered in if answered { self?.respondingAgain() } }
    }
    func settleVisibility() {}

    // A WebKit page has no CDP target, so its id stands in and a test finds the page by it through debug.pages.
    // A sleeping page has nothing to picture, so its tile stays plain.
    func askThumbnail(_ done: @escaping (NSImage) -> Void) {
        guard let web else { return }
        thumbnailReady = done
        let conf = WKSnapshotConfiguration()
        conf.snapshotWidth = 512
        web.takeSnapshot(with: conf) { [weak self] image, _ in
            guard let self, let image, let ready = thumbnailReady else { return }
            thumbnailReady = nil
            ready(image)
        }
    }

    func dropThumbnail() { thumbnailReady = nil }
    var thumbnailAsked: Bool { thumbnailReady != nil }

    // In the screen size mode a true size shot is the picked width in points, so a pixel is one of the screen's own.
    func screenshot(trueSize: Bool = false) async throws -> CGImage {
        guard let web else { throw PageError("the page is asleep") }
        let conf = WKSnapshotConfiguration()
        if trueSize, let size = screen?.size { conf.snapshotWidth = NSNumber(value: size.width) }
        let image: NSImage = try await withCheckedThrowingContinuation { done in
            web.takeSnapshot(with: conf) { image, error in
                if let image { return done.resume(returning: image) }
                done.resume(throwing: PageError("takeSnapshot failed: \(error?.localizedDescription ?? "no image")"))
            }
        }
        guard let cg = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else {
            throw PageError("takeSnapshot gave an image with no bitmap")
        }
        return cg
    }

    // MARK: Dialogs

    func run(_ dialog: PageDialog, answer: @escaping (PageDialogAnswer) -> Void) {
        let ticket = DialogTicket(answer)
        guard let dialogs, !closing else {
            Log.line("\(dialog.kind.rawValue) on \(profile.logged(url?.host() ?? "a page")) with no presenter, answered with the default")
            return ticket.answer(dialog.kind == .alert || dialog.kind == .beforeUnload ? .accept(text: nil) : .cancel)
        }
        Log.line("\(dialog.kind.rawValue) on \(profile.logged(url?.host() ?? "a page"))")
        openDialog = ticket
        let reply: (PageDialogAnswer) -> Void = { [weak self] value in
            ticket.answer(value)
            guard let self else { return }
            if openDialog === ticket {
                openDialog = nil
                presented = nil
            }
            nextSignIn()
            runAfterDialog()
        }
        presented = (dialog, reply)
        promptDraft = nil
        dialogs.present(dialog, from: self, reply: reply)
    }

    // A lend's end waits out the page's dialogs, so each way one ends runs what waited once none is left.
    func runAfterDialog() {
        guard !holdsDialog, !afterDialog.isEmpty else { return }
        let waiting = afterDialog
        afterDialog = []
        for next in waiting { next() }
    }

    func nextSignIn() {
        guard dialogs != nil, openDialog == nil, !signIns.isEmpty else { return }
        let signIn = signIns.removeFirst()
        openSignIn = signIn
        let title = signIn.proxy ? "Sign in to the proxy \(signIn.site)" : "Sign in to \(signIn.site)"
        let message = signIn.secure ? "" : "This site doesn't use a secure connection, so others on the network can see the password."
        run(PageDialog(kind: .signIn, title: title, message: message, defaultText: nil)) { [weak self, profile] answer in
            self?.openSignIn = nil
            if case .signIn(let user, let password) = answer {
                Log.line("sign-in on \(profile.logged(signIn.site)) sent")
                signIn.answer(.useCredential, URLCredential(user: user, password: password, persistence: .forSession))
            } else {
                Log.line("sign-in on \(profile.logged(signIn.site)) cancelled")
                signIn.answer(.rejectProtectionSpace, nil)
            }
        }
    }

    // A page that moves to a new document ends the sign-ins its old one asked for, as Chromium's do.
    func dropSignIns(_ answer: URLSession.AuthChallengeDisposition = .cancelAuthenticationChallenge) {
        defer { runAfterDialog() }
        if !signIns.isEmpty { Log.line("the engine dropped \(signIns.count) waiting sign-ins") }
        for signIn in signIns { signIn.answer(answer, nil) }
        signIns = []
        guard let signIn = openSignIn, let ticket = openDialog else { return }
        openSignIn = nil
        ticket.drop()
        openDialog = nil
        presented = nil
        dialogs?.dismissDialog(from: self)
        signIn.answer(answer, nil)
    }

    // Chromium titles a page's dialog with its origin, so WebKit's dialogs say the same.
    static func dialogTitle(_ frame: WKFrameInfo) -> String {
        let origin = frame.securityOrigin
        guard !origin.host.isEmpty else { return "This page says" }
        return "\(origin.site) says"
    }

    // MARK: Private WebKit calls

    // WebKit adds every page's visits to the profile's visited links itself, so a page kept out of history adds none.
    func followRecord() {
        if let web { WebKitSPI.setAddsVisitedLinks.set(web, (profile.isOffRecord(self) ? 0 : 1) as UInt) }
    }
}
