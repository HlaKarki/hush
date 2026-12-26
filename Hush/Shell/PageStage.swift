import AppKit

// The card's contents: the shown page, or a split's pages side by side, with the focused page's print preview over all of it.
@MainActor
final class PageStage: NSObject, PageWebDialogPresenter, NSSplitViewDelegate {
    struct HeldDialog {
        weak var page: HushPage?
        let dialog: PageWebDialog
    }

    private struct Pane {
        weak var page: HushPage?
    }

    private(set) weak var page: HushPage?
    private var paneRefs: [Pane] = []
    // Claude's page takes the card in place of the shown tab's panes, with its own strip above it.
    private(set) weak var claudePage: HushPage?
    private(set) weak var claudeWindow: AgentWindow?
    var claudeBar: ClaudePageBar { claudeView.bar }
    let claudeView = ClaudePageView()
    // What a page of Claude's asks through while the user has it.
    var claudeDialogs: () -> PageDialogPresenter? = { nil }
    weak var asker: PagePermissionPresenter?
    var onClaudeEnded: (() -> Void)?
    var onFocusBack: (() -> Void)?
    var showsClaudePage: Bool { claudePage != nil }
    // The tab's own previews wait while Claude's page shows, and come back as they were.
    private var tabPreviewShown = false
    private var tabPickShown = false
    private var tabDrawerShown = false
    // A page in full screen fills the card alone, even from a split.
    weak var solo: HushPage? {
        didSet { if solo !== oldValue { arrange() } }
    }
    // A tab keeps its print preview while another tab shows, the way Chrome's preview belongs to its tab.
    private(set) var webDialogs: [ObjectIdentifier: HeldDialog] = [:]
    let overlay = WebDialogOverlay()
    private(set) lazy var cover = Later<CrashCover> { [weak self] in
        let cover = CrashCover()
        cover.onReload = { [weak self] in self?.page?.reload() }
        return cover
    }
    private(set) lazy var hangPrompt = Later<HangPrompt> { [weak self] in
        let prompt = HangPrompt()
        prompt.onWait = { [weak self] in self?.page?.waitForHung() }
        prompt.onReload = { [weak self] in self?.page?.reload() }
        return prompt
    }
    let linkStatus = LinkStatus()
    let pick = Later<PickLayer> { PickLayer() }
    let drawer = Later<BoostDrawer> { BoostDrawer() }
    private weak var statusPage: HushPage?
    struct Drive {
        let lend: String
        let page: HushPage
        let look: DriveOverlay.Look
        let press: () -> Void
        let stop: () -> Void
        let tried: (String) -> Void
    }
    private struct ShownDrive {
        weak var page: HushPage?
        let view: DriveOverlay
    }
    private var drives: [String: ShownDrive] = [:]
    private let split = NSSplitView()
    private let group = PaneGroupView()
    private var paneCards: [ObjectIdentifier: PaneCard] = [:]
    private weak var mainWindow: NSWindow?
    private var arranging = false
    // A split that arrived before the card had a width gets its equal shares at the first real layout.
    private var evenOut = false

    init(card: NSView, window: NSWindow) {
        self.mainWindow = window
        super.init()
        split.isVertical = true
        split.dividerStyle = .thin
        split.delegate = self
        group.isVertical = true
        group.delegate = self
        card.addSubview(split)
        split.pin(to: card)
        claudeView.isHidden = true
        claudeView.onEnter = { [weak self] in self?.enterClaudePage() }
        card.addSubview(claudeView)
        claudeView.pin(to: card)
        // The cover follows the page's frame by hand, since in a split it sits over one pane only.
        card.addSubview(cover.slot)
        card.addSubview(linkStatus)
        card.addSubview(hangPrompt.slot)
        // Zap, Capture and the Boost drawer sit over the page and under the print preview, and follow the page's frame by
        // hand like the cover.
        card.addSubview(pick.slot)
        card.addSubview(drawer.slot)
        card.addSubview(overlay)
        overlay.pin(to: card)
    }

    var pageHost: NSView? { claudePage?.hostView ?? page?.hostView }
    var focusHost: NSView? {
        if claudePage != nil, claudeView.cover != .none { return claudeView.shield.made }
        return claudePage?.hostView ?? overlay.dialog?.hostView ?? driveShield ?? page?.hostView
    }
    private var driveShield: ClaudeShield? {
        drives.values.first { $0.page === page && $0.view.shield.cover != .none }?.view.shield
    }
    var panes: [HushPage] { paneRefs.compactMap(\.page) }

    // The same panes again only move the focus, so no page view leaves the window.
    func show(_ next: [HushPage], focused: HushPage?) {
        for gone in panes where !next.contains(where: { $0 === gone }) { gone.onShownMoved = nil }
        for pane in next { pane.onShownMoved = { [weak self] in self?.placeOverPage() } }
        paneRefs = next.map { Pane(page: $0) }
        page = focused
        arrange()
        refresh(focused)
        overlay.show(focused.flatMap { webDialogs[ObjectIdentifier($0)]?.dialog })
    }

    func refresh(_ changed: HushPage?) {
        guard changed === page else { return }
        // A tab's crash cover, hang prompt and status belong to the tab, so none shows over Claude's page.
        guard !showsClaudePage else { return }
        let host = page?.url?.host()
        if let crash = page?.crash { cover.view.show(crash, host: host) } else { cover.made?.show(nil, host: host) }
        let hung = page?.isHung == true
        let appears = (hung ? hangPrompt.view : hangPrompt.made)?.show(host: host, hung: hung) ?? false
        placeOverPage()
        // placeOverPage gives the prompt its frame, so it grows about its center only after that.
        if appears, let prompt = hangPrompt.made { Motion.enter(prompt, name: "hung", scale: 0.97, duration: 0.18) }
    }

    var statusHeld = false {
        didSet { if statusHeld { hideStatus() } }
    }

    // MARK: Claude's page

    // The user needs to act on a task's page, so it shows in the card under its strip while the tab's panes wait hidden.
    // It answers false when the page went away before the task could lend it, and the tab then stays as it was.
    @discardableResult
    func showClaudePage(_ page: HushPage, task: AgentWindow, focus: Bool, cover next: ClaudeCover) -> Bool {
        if claudeWindow !== task || claudePage !== page {
            if let old = claudeWindow, old !== task { old.takeBack(wakeFor: nil, quiet: true) }
            guard task.lend(page, to: self) else { return false }
            claudeWindow = task
            split.isHidden = true
            claudeView.isHidden = false
            hideStatus()
            cover.made?.show(nil, host: nil)
            _ = hangPrompt.made?.show(host: nil, hung: false)
            setClaudeCovered(true)
        }
        coverClaudePage(next)
        claudeView.layoutSubtreeIfNeeded()
        if focus, let host = focusHost { _ = mainWindow?.focusPage(in: host) }
        return true
    }

    // Until the user takes the task over only Claude may touch its page. A page that turns into the user's by itself, as at an
    // approval or Claude's end, keeps their keyboard out, since the next Space would press whatever Claude left focused.
    func shieldClaudePage(_ up: Bool) {
        if up { coverClaudePage(.all) } else if claudeView.cover == .all { coverClaudePage(.keys) }
    }

    func enterClaudePage() { coverClaudePage(.none) }

    // The user's own click in the page is what puts their keyboard there.
    func keysWent(to responder: NSResponder?) {
        guard let view = responder as? NSView else { return }
        if claudeView.cover == .keys, let host = claudePage?.hostView, view.isDescendant(of: host) { coverClaudePage(.none) }
        for shown in drives.values where shown.view.shield.cover == .keys {
            if let page = shown.page, Self.holds(page, view) { cover(page, in: shown.view, .none) }
        }
    }

    // The size bar sits in the page's view and stays the user's, so a key or a click there isn't one in the page.
    private static func holds(_ page: HushPage, _ view: NSView) -> Bool {
        view.isDescendant(of: page.hostView) && page.screenChrome.map { view.isDescendant(of: $0) } != true
    }

    private func coverClaudePage(_ next: ClaudeCover) {
        guard let claudePage, claudeView.cover != next else { return }
        let focused = claudeFocused
        let shield = claudeView.shield.view
        shield.page = claudePage
        shield.cover = next
        claudePage.ignoresPointer = next == .all
        if focused { onFocusBack?() }
    }

    // A page that closed or a dialog that was withdrawn leaves the keyboard on the window itself, so that counts too.
    private var claudeFocused: Bool {
        guard claudeWindow != nil, let window = mainWindow, let at = window.firstResponder else { return false }
        return at === window || (at as? NSView)?.isDescendant(of: claudeView.pageArea) == true
    }

    // The card shows one of the task's pages while the task's own window keeps the others.
    func adoptClaudePage(_ page: HushPage) {
        let focused = claudeFocused
        if claudePage !== page { claudePage?.ignoresPointer = false }
        claudePage = page
        claudeView.isHidden = false
        let host = page.hostView
        host.removeFromSuperview()
        claudeView.pageArea.addSubview(host, positioned: .below, relativeTo: claudeView.shield.slot)
        page.ignoresPointer = claudeView.cover == .all
        claudeView.shield.made?.page = page
        host.frame = claudeView.pageArea.bounds
        host.autoresizingMask = [.width, .height]
        host.isHidden = false
        // A blank page draws the backdrop Chromium shows, since its own picture is transparent.
        if page.commits == 0 || page.url?.absoluteString == "about:blank" { page.showBlankBackdrop() }
        claudeView.needsLayout = true
        claudeView.layoutSubtreeIfNeeded()
        if focused { onFocusBack?() }
    }

    // AgentWindow calls this on the way out, whether the user left, the last page closed or the task ended. A task switch stays quiet, since the
    // new page already belongs to another task.
    func letGoClaudePage(_ task: AgentWindow, quiet: Bool = false) {
        guard claudeWindow === task else { return }
        let focused = claudeFocused
        claudePage?.ignoresPointer = false
        claudePage?.hostView.removeFromSuperview()
        claudePage = nil
        claudeView.shield.made?.page = nil
        claudeView.shield.made?.cover = .none
        claudeBar.endHint()
        claudeWindow = nil
        claudeView.isHidden = true
        split.isHidden = false
        setClaudeCovered(false)
        arrange()
        refresh(page)
        // The engine can take a moment to notice a pane came back, so each one says so at once.
        if !quiet { for pane in visiblePanes { pane.markVisible() } }
        if focused { onFocusBack?() }
        if !quiet { onClaudeEnded?() }
    }

    // The tab's own bars, prompts and previews wait under Claude's page, and come back when the user returns.
    private func setClaudeCovered(_ covered: Bool) {
        for shown in drives.values { shown.view.isHidden = covered }
        if covered {
            tabPreviewShown = overlay.isHidden == false
            tabPickShown = pick.made.map { !$0.isHidden } ?? false
            tabDrawerShown = drawer.made.map { !$0.isHidden } ?? false
            overlay.isHidden = true
            pick.made?.isHidden = true
            drawer.made?.isHidden = true
        } else {
            overlay.isHidden = !tabPreviewShown || overlay.dialog == nil
            pick.made?.isHidden = !tabPickShown
            drawer.made?.isHidden = !tabDrawerShown
            tabPreviewShown = false
            tabPickShown = false
            tabDrawerShown = false
            for shown in drives.values { shown.view.isHidden = false }
            placeOverPage()
        }
    }

    func refreshClaudeBar(_ info: ClaudePageBar.Info, pages: [String], shown: Int?) {
        claudeBar.show(info)
        claudeBar.showPages(pages, shown: shown)
        claudeView.needsLayout = true
        claudeView.layoutSubtreeIfNeeded()
    }

    // A hidden tab can still send a late status, so only a shown pane's reaches the card.
    func showStatus(of changed: HushPage) {
        guard !statusHeld, !showsClaudePage, visiblePanes.contains(where: { $0 === changed }) else { return }
        if changed.statusText.isEmpty {
            if changed === statusPage { hideStatus() }
            return
        }
        statusPage = changed
        linkStatus.show(changed.statusText)
        placeStatus()
    }

    private func hideStatus() {
        statusPage = nil
        linkStatus.isHidden = true
    }

    private func placeStatus() {
        guard let host = statusPage?.hostView, !linkStatus.isHidden, let card = linkStatus.superview else { return }
        let frame = host.superview.map { $0.convert(host.frame, to: card) } ?? card.bounds
        linkStatus.place(over: frame, flipped: card.isFlipped)
    }

    var driveViews: [(lend: String, view: DriveOverlay)] { drives.sorted { $0.key < $1.key }.map { ($0.key, $0.value.view) } }

    // A tab switch is the user's own key or click, so the glow and pill come and go with the page and only Claude's start and end animate.
    func showDrives(_ next: [Drive], animated: Bool) {
        guard let card = pick.slot.superview else { return }
        for (lend, shown) in drives where !next.contains(where: { $0.lend == lend && $0.page === shown.page }) {
            drives[lend] = nil
            let view = shown.view
            cover(shown.page, in: view, .none)
            if animated {
                Motion.exit(view, name: "drive", duration: 0.15) { view.removeFromSuperview() }
            } else {
                view.removeFromSuperview()
            }
        }
        var fresh: [DriveOverlay] = []
        for drive in next {
            let known = drives[drive.lend]?.view
            let view = known ?? DriveOverlay()
            view.pill.button.onClick = drive.press
            view.pill.stop.onClick = drive.stop
            view.shield.onTry = drive.tried
            view.shield.onEnter = { [weak self, weak view, weak page = drive.page] in
                if let view { self?.cover(page, in: view, .none) }
            }
            view.isHidden = showsClaudePage
            if known == nil {
                // The shield takes every click under it, so the prompt over a page that hangs stays above it.
                card.addSubview(view, positioned: .below, relativeTo: hangPrompt.slot)
                drives[drive.lend] = ShownDrive(page: drive.page, view: view)
                fresh.append(view)
            }
            // A click that let the user's keys in lasts as long as the look, so a refresh with the same one leaves the cover alone.
            if view.look != drive.look {
                view.show(drive.look)
                cover(drive.page, in: view, drive.look.cover)
            }
        }
        placeDrives()
        guard animated else { return }
        for view in fresh { Motion.enter(view, name: "drive", scale: 0.95, duration: 0.18, grow: view.pill) }
    }

    private func cover(_ page: HushPage?, in view: DriveOverlay, _ next: ClaudeCover) {
        guard view.shield.cover != next else { return }
        let at = mainWindow?.firstResponder as? NSView
        let focused = at.map { at in at.isDescendant(of: view) || page.map { Self.holds($0, at) } == true } ?? false
        view.shield.page = page
        view.shield.cover = next
        page?.ignoresPointer = next == .all
        if focused { onFocusBack?() }
    }

    func drivenPage(under view: NSView) -> HushPage? { drives.values.first { $0.view.shield === view }?.page }

    private func placeDrives() {
        for shown in drives.values {
            guard let page = shown.page, let card = shown.view.superview else { continue }
            let host = page.hostView
            shown.view.frame = host.superview.map { $0.convert(host.frame, to: card) } ?? card.bounds
            shown.view.shield.frame = host.convert(page.shownFrame, to: shown.view)
            shown.view.asked = shown.view.pill.asks ? page.agentStagedBox.map { host.convert($0, to: shown.view) } : nil
            shown.view.layoutSubtreeIfNeeded()
        }
    }

    private func placeOverPage() {
        placeStatus()
        placeDrives()
        guard let host = page?.hostView, let card = cover.slot.superview else { return }
        let frame = host.superview.map { $0.convert(host.frame, to: card) } ?? card.bounds
        if let cover = cover.made, !cover.isHidden { cover.frame = frame }
        if let pick = pick.made, !pick.isHidden {
            pick.frame = page.map { host.convert($0.shownFrame, to: card) } ?? frame
        }
        var under = frame
        under.size.height -= page?.screenBarHeight ?? 0
        if card.isFlipped { under.origin.y += page?.screenBarHeight ?? 0 }
        if let drawer = drawer.made, !drawer.isHidden {
            let width = min(BoostDrawer.width, under.width - 20)
            drawer.frame = NSRect(x: under.maxX - 10 - width, y: under.minY + 10, width: width, height: max(under.height - 20, 0))
        }
        guard let hangPrompt = hangPrompt.made, !hangPrompt.isHidden else { return }
        let size = NSSize(width: min(HangPrompt.width, under.width - 20), height: hangPrompt.fittingSize.height)
        let y = card.isFlipped ? under.minY + 10 : under.maxY - 10 - size.height
        hangPrompt.frame = NSRect(origin: NSPoint(x: under.midX - size.width / 2, y: y), size: size)
    }

    func showDrawer(site: String, css: String, js: String, on: Bool) {
        drawer.view.show(site: site, css: css, js: js, on: on)
        placeOverPage()
    }

    func hideDrawer() { drawer.made?.stop() }

    func startPick() {
        guard let host = page?.hostView else { return }
        pick.view.start(over: host)
        placeOverPage()
    }

    func forget(_ closed: HushPage) {
        if let held = webDialogs.removeValue(forKey: ObjectIdentifier(closed)) { overlay.remove(held.dialog) }
    }

    func dialogHas(_ responder: NSResponder?) -> Bool {
        (responder as? NSView)?.isDescendant(of: overlay) ?? false
    }

    // MARK: PageWebDialogPresenter

    func show(_ dialog: PageWebDialog, for page: HushPage) {
        webDialogs[ObjectIdentifier(page)] = HeldDialog(page: page, dialog: dialog)
        dialog.onChange = { [weak self, weak page] in page.map { self?.refocus($0) } }
        guard page === self.page else { return }
        overlay.show(dialog)
        guard dialog.asked else { return refocus(page) }
        _ = mainWindow?.focusPage(in: dialog.hostView)
    }

    func closed(_ dialog: PageWebDialog, for page: HushPage) {
        let key = ObjectIdentifier(page)
        guard webDialogs[key]?.dialog === dialog else { return }
        webDialogs[key] = nil
        guard page === self.page, let window = mainWindow else { return overlay.remove(dialog) }
        // AppKit hands focus to the window once the preview's view leaves it, so the page takes it back.
        let hadFocus = window.firstResponder === window || dialogHas(window.firstResponder)
        overlay.remove(dialog)
        if hadFocus { _ = window.focusPage(in: focusHost ?? page.hostView) }
    }

    // The preview's load swaps in the view that takes keys, and AppKit drops focus to the window when the old one goes.
    private func refocus(_ page: HushPage) {
        guard page === self.page, let dialog = overlay.dialog, let window = mainWindow else { return }
        let responder = window.firstResponder
        let underPreview = (responder as? NSView).map { $0.isDescendant(of: page.hostView) || drivenPage(under: $0) === page } ?? false
        guard responder === window || underPreview || dialogHas(responder) else { return }
        _ = window.focusPage(in: dialog.hostView)
    }

    // MARK: Layout

    private var visiblePanes: [HushPage] {
        let all = panes
        if let solo, all.contains(where: { $0 === solo }) { return [solo] }
        return all
    }

    private func arrange() {
        // The engine sends no empty status when a page leaves the card, so the pill goes with its page.
        if !linkStatus.isHidden, !visiblePanes.contains(where: { $0 === statusPage }) { hideStatus() }
        split.isHidden = showsClaudePage
        let hosts = visiblePanes.map(\.hostView)
        arrangeGroup(hosts.count > 1 ? hosts : [])
        (split.superview as? CardView)?.bare = hosts.count > 1
        let views: [NSView] = hosts.count > 1 ? [group] : hosts
        guard split.arrangedSubviews != views else {
            if evenOut {
                split.superview?.layoutSubtreeIfNeeded()
                evenGroup()
            }
            return
        }
        arranging = true
        defer { arranging = false }
        for view in split.arrangedSubviews where !views.contains(view) {
            split.removeArrangedSubview(view)
            view.removeFromSuperview()
        }
        for (index, view) in views.enumerated() where split.arrangedSubviews.firstIndex(of: view) != index {
            view.removeFromSuperview()
            view.translatesAutoresizingMaskIntoConstraints = true
            split.insertArrangedSubview(view, at: index)
        }
        split.adjustSubviews()
        if evenOut {
            split.superview?.layoutSubtreeIfNeeded()
            evenGroup()
        }
    }

    // Each host leaves the outer split before it joins its card, and the reverse, so no view sits in both at once.
    private func arrangeGroup(_ hosts: [NSView]) {
        let cards = hosts.map(paneCard)
        let kept = Set(cards.map(ObjectIdentifier.init))
        for (key, card) in paneCards where !kept.contains(ObjectIdentifier(card)) {
            paneCards[key] = nil
            if card.host.superview === card { card.host.removeFromSuperview() }
        }
        let views: [NSView] = cards
        guard group.arrangedSubviews != views else { return }
        for view in group.arrangedSubviews where !views.contains(view) {
            group.removeArrangedSubview(view)
            view.removeFromSuperview()
        }
        for (index, card) in views.enumerated() where group.arrangedSubviews.firstIndex(of: card) != index {
            card.removeFromSuperview()
            group.insertArrangedSubview(card, at: index)
        }
        evenOut = !hosts.isEmpty
    }

    private func paneCard(for host: NSView) -> PaneCard {
        let card = paneCards[ObjectIdentifier(host)] ?? PaneCard(host: host)
        paneCards[ObjectIdentifier(host)] = card
        if host.superview !== card {
            if host.superview === split { split.removeArrangedSubview(host) }
            host.removeFromSuperview()
            card.hold()
        }
        return card
    }

    private func evenGroup() {
        let count = group.arrangedSubviews.count
        let width = group.bounds.width
        guard count > 1, width > 0 else { return }
        evenOut = false
        arranging = true
        defer { arranging = false }
        group.adjustSubviews()
        let each = (width - group.dividerThickness * CGFloat(count - 1)) / CGFloat(count)
        for index in 0..<(count - 1) {
            group.setPosition((each * CGFloat(index + 1) + group.dividerThickness * CGFloat(index)).rounded(), ofDividerAt: index)
        }
    }

    func splitViewDidResizeSubviews(_ notification: Notification) {
        placeOverPage()
        if notification.object as? NSSplitView === group, evenOut, !arranging { evenGroup() }
    }

    func splitView(_ splitView: NSSplitView, constrainMinCoordinate proposedMinimumPosition: CGFloat,
                   ofSubviewAt dividerIndex: Int) -> CGFloat {
        max(proposedMinimumPosition, 160)
    }

    func splitView(_ splitView: NSSplitView, constrainMaxCoordinate proposedMaximumPosition: CGFloat,
                   ofSubviewAt dividerIndex: Int) -> CGFloat {
        let length = splitView.isVertical ? splitView.bounds.width : splitView.bounds.height
        return min(proposedMaximumPosition, length - 160)
    }
}

// A split's page sits in its own rounded card, the way the card holds a single page.
@MainActor
private final class PaneCard: NSView {
    let host: NSView

    init(host: NSView) {
        self.host = host
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerRadius = 10
        layer?.masksToBounds = true
        layer?.borderWidth = 0.5
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    func hold() {
        host.translatesAutoresizingMaskIntoConstraints = true
        host.frame = bounds
        host.autoresizingMask = [.width, .height]
        addSubview(host)
    }

    override var wantsUpdateLayer: Bool { true }

    override func updateLayer() {
        layer?.backgroundColor = NSColor.textBackgroundColor.cgColor
        layer?.borderColor = NSColor.labelColor.withAlphaComponent(0.1).cgColor
    }
}

// The gap between a split's cards shows the Space's color, so the divider draws nothing.
@MainActor
private final class PaneGroupView: NSSplitView {
    override var dividerThickness: CGFloat { 8 }
    override func drawDivider(in rect: NSRect) {}
}
