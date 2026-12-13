import AppKit
import WebKit

// One window's pages on one profile. WebKit has no browser object, so this only groups the web views the window shows.
@MainActor
final class HushBrowser: NSObject {
    private unowned let engine: HushEngine
    let profile: HushProfile
    private(set) var pages: [HushPage] = []
    private(set) weak var window: NSWindow?
    private var home: HomeWindow?
    var isFront: Bool {
        get { home?.isFront ?? false }
        set {
            home?.isFront = newValue
            profile.extensions.focusChanged()
        }
    }
    func follow(_ frame: NSRect) {
        guard let home, home.frame != frame else { return }
        home.setFrame(frame, display: false)
    }
    var onNewPage: ((HushPage, _ foreground: Bool, _ opener: HushPage?, _ opening: PageOpening) -> Void)?
    var onPageClosed: ((HushPage) -> Void)?
    var actions: [ExtensionAction] { profile.extensions.actions(in: self) }
    var offHere: [ExtensionAction] { profile.extensions.offHere(in: self) }
    var onActions: (() -> Void)?
    var onPopup: ((ExtensionPopup) -> Void)?
    var onPopupClosed: ((ExtensionPopup) -> Void)?
    let windowID: String
    // A closed page's state by its session, newest last, so Cmd+Shift+T brings its history back.
    private var closedPages: [(session: Int, state: PageState)] = []

    let isPopup: Bool
    weak var opener: HushBrowser?
    // A pop-up's size from its window.open features, which the shell gives its window.
    let initialFrame: NSRect?

    init(engine: HushEngine, windowID: String, profile: HushProfile, popup: Bool = false, size: NSSize? = nil) {
        self.engine = engine
        self.windowID = windowID
        self.profile = profile
        isPopup = popup
        initialFrame = size.map { NSRect(origin: .zero, size: $0) }
        super.init()
    }

    var profileFolder: String { profile.folder }

    func setWindow(_ window: NSWindow) {
        self.window = window
        home = window as? HomeWindow
    }

    func favicon(for url: URL) async -> NSImage? { await profile.icon(for: url) }

    let suggestions = SuggestFetch()
    var ranking: Task<Void, Never>?

    func makePage() -> HushPage {
        track(HushPage(configuration: profile.configuration(), profile: profile))
    }

    func makePage(on configuration: WKWebViewConfiguration) -> HushPage {
        track(HushPage(configuration: configuration, profile: profile))
    }

    // A page made from saved state loads on the next turn unless something puts it to sleep first.
    func makePage(from state: PageState) -> HushPage {
        track(HushPage(profile: profile, state: state))
    }

    // The copy takes the source's state, so it comes with the history, and a sleeping source stays asleep.
    func duplicate(_ page: HushPage) -> HushPage {
        makePage(from: page.savedState)
    }

    func closePage(_ page: HushPage) {
        if page.address != nil, !profile.isOffRecord(page) {
            closedPages.append((page.sessionID, page.savedState))
            if closedPages.count > 25 { closedPages.removeFirst() }
        }
        page.close()
        drop(page)
    }

    func restore(_ session: Int) async -> HushPage? {
        guard let index = closedPages.lastIndex(where: { $0.session == session }) else { return nil }
        return makePage(from: closedPages.remove(at: index).state)
    }

    func canRestore(_ session: Int) -> Bool { closedPages.contains { $0.session == session } }

    // Both browsers use the profile's one data store, so the web view moves with its history and session intact.
    func take(_ page: HushPage, from other: HushBrowser) {
        other.pages.removeAll { $0 === page }
        wire(page)
    }

    private func track(_ page: HushPage) -> HushPage {
        wire(page)
        return page
    }

    private func wire(_ page: HushPage) {
        page.closed = { [weak self] closed in self?.drop(closed) }
        // Only a Space's browser sits on a home window, so a Little window's or a task's page never counts as a tab.
        page.inTabs = { [weak self] in self?.home != nil }
        // A pop-up shows one page, so a tab it opens goes to the browser of the Space it opened from.
        page.makeOpened = { [weak self] conf in
            guard let self else { return nil }
            let into = isPopup ? engine.tabHome?(self) ?? self : self
            return into.track(HushPage(configuration: conf ?? into.profile.configuration(), profile: into.profile))
        }
        page.opened = { [weak self] new, foreground, opener, opening in
            guard let self else { return }
            let into = engine.browsers.first { $0.pages.contains { $0 === new } } ?? self
            Log.line("adopted a \(foreground ? "foreground" : "background") page into \(into.windowID)")
            into.onNewPage?(new, foreground, opener, opening)
        }
        page.makePopup = { [weak self] conf, size in
            guard let self else { return nil }
            return engine.openPopup(profile, configuration: conf, size: size, opener: self)
        }
        page.browser = self
        pages.append(page)
        profile.extensions.joined(page)
    }

    private func drop(_ page: HushPage) {
        guard let index = pages.firstIndex(where: { $0 === page }) else { return }
        pages.remove(at: index)
        page.browser = nil
        profile.extensions.left(page)
        onPageClosed?(page)
    }

    func closeAllPages() {
        for page in pages {
            page.close()
            page.browser = nil
        }
        pages.removeAll()
    }

    // A quit keeps the window's pages under an id the next launch restores, as the engine's closed window record does.
    // A task's window keeps nothing, since its pages stay out of the Space's history.
    func closeWithPages(after gap: TimeInterval) {
        let keep = !pages.isEmpty && !pages.allSatisfy(profile.isOffRecord)
        guard keep else { return closeKept(after: gap, keep: false) }
        Task {
            await withTaskGroup(of: Void.self) { group in
                for page in pages { group.addTask { await page.readForms() } }
            }
            closeKept(after: gap, keep: true)
        }
    }

    private func closeKept(after gap: TimeInterval, keep: Bool) {
        let window = keep ? profile.keepWindow(pages.map(\.savedState)) : nil
        if let window { Log.line("kept \(pages.count) pages of \(windowID) as closed window \(window)") }
        for page in pages { page.letGo() }
        guard gap > 0 else { return close(restoration: window) }
        DispatchQueue.main.asyncAfter(deadline: .now() + gap) { self.close(restoration: window) }
    }

    // WebKit has nothing to tear down for a window, so the close reports back on the next turn, the way the engine's call would.
    // The engine stops counting the browser at once, so a state read before that turn sees it gone.
    func close(restoration: Int? = nil) {
        guard engine.letGo(self) else { return }
        DispatchQueue.main.async { [self] in
            for page in pages {
                page.close()
                page.browser = nil
            }
            pages.removeAll()
            engine.browserClosed(self, restoration: restoration)
        }
    }

    // MARK: Extensions

    func runAction(_ id: String) { profile.extensions.run(id, in: self) }
    func runExtensionKey(_ event: NSEvent, passedOnBy page: HushPage) -> Bool {
        (page.web as? PageWebView)?.handed === event && profile.extensions.performCommand(for: event, in: self)
    }
    func unpin(_ id: String) { profile.extensions.unpin(id) }
    func pin(_ id: String) { profile.extensions.pin(id) }
    func closePopup(_ popup: ExtensionPopup) { profile.extensions.close(popup) }
}
